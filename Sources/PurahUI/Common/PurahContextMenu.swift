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
private struct PurahContextMenuEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

public extension EnvironmentValues {
    /// Controls whether `.purahContextMenu(...)` installs its transparent AppKit
    /// right-click catcher overlay. Defaults to `true` in live windows; headless
    /// `ImageRenderer` rasterizers set this to `false` because SwiftUI's
    /// `ImageRenderer` paints an opaque placeholder over `NSViewRepresentable`.
    var purahContextMenuEnabled: Bool {
        get { self[PurahContextMenuEnabledKey.self] }
        set { self[PurahContextMenuEnabledKey.self] = newValue }
    }
}

public struct PurahContextMenuModifier: ViewModifier {
    let entries: [PurahDropdownEntry]?
    let entriesProvider: (@MainActor () -> [PurahDropdownEntry])?
    let store: PurahWorkspaceStore?
    let isFallbackHostMenu: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.purahContextMenuEnabled) private var contextMenuEnabled

    public init(
        entries: [PurahDropdownEntry],
        store: PurahWorkspaceStore?,
        isFallbackHostMenu: Bool = false
    ) {
        self.entries = entries
        self.entriesProvider = nil
        self.store = store
        self.isFallbackHostMenu = isFallbackHostMenu
    }

    public init(
        store: PurahWorkspaceStore?,
        isFallbackHostMenu: Bool = false,
        entriesProvider: @escaping @MainActor () -> [PurahDropdownEntry]
    ) {
        self.entries = nil
        self.entriesProvider = entriesProvider
        self.store = store
        self.isFallbackHostMenu = isFallbackHostMenu
    }

    public func body(content: Content) -> some View {
        if contextMenuEnabled {
            content.overlay(
                PurahContextMenuInstaller(
                    entries: entries,
                    entriesProvider: entriesProvider,
                    store: store,
                    colorScheme: colorScheme,
                    isFallbackHostMenu: isFallbackHostMenu
                )
            )
        } else {
            content
        }
    }
}

public extension View {
    /// Right-click with a menu drawn from the active theme.
    func purahContextMenu(
        _ entries: [PurahDropdownEntry],
        store: PurahWorkspaceStore? = nil,
        isFallbackHostMenu: Bool = false
    ) -> some View {
        modifier(
            PurahContextMenuModifier(
                entries: entries,
                store: store,
                isFallbackHostMenu: isFallbackHostMenu
            )
        )
    }

    /// Right-click with a lazily constructed menu, evaluated only on right-click
    /// so scrolling lists do not allocate context menu entries during layout.
    func purahContextMenu(
        store: PurahWorkspaceStore? = nil,
        isFallbackHostMenu: Bool = false,
        entries: @escaping @MainActor () -> [PurahDropdownEntry]
    ) -> some View {
        modifier(
            PurahContextMenuModifier(
                store: store,
                isFallbackHostMenu: isFallbackHostMenu,
                entriesProvider: entries
            )
        )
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
    let isFallbackHostMenu: Bool

    func makeNSView(context: Context) -> PurahContextMenuCatcherView {
        let view = PurahContextMenuCatcherView()
        view.entries = entries ?? []
        view.entriesProvider = entriesProvider
        view.store = store
        view.colorScheme = colorScheme
        view.isFallbackHostMenu = isFallbackHostMenu
        return view
    }

    func updateNSView(_ nsView: PurahContextMenuCatcherView, context: Context) {
        nsView.entries = entries ?? []
        nsView.entriesProvider = entriesProvider
        nsView.store = store
        nsView.colorScheme = colorScheme
        nsView.isFallbackHostMenu = isFallbackHostMenu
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
    /// Test-only hook allowing headless unit tests to simulate `NSApp.currentEvent`
    /// during `hitTest(_:)` without posting a live system event.
    internal static var testingCurrentEventOverride: NSEvent? = nil

    var entries: [PurahDropdownEntry] = []
    var entriesProvider: (@MainActor () -> [PurahDropdownEntry])?
    weak var store: PurahWorkspaceStore?
    var colorScheme: ColorScheme = .dark
    var isFallbackHostMenu: Bool = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            PurahContextMenuController.shared.dismiss(ifOwnedBy: self)
        }
    }

    private static func isContextMenuEvent(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        if event.type == .rightMouseDown { return true }
        if event.type == .leftMouseDown && event.modifierFlags.contains(.control) {
            return true
        }
        return false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let currentEvent = Self.testingCurrentEventOverride ?? NSApp?.currentEvent
        guard Self.isContextMenuEvent(currentEvent) else { return nil }
        guard let hit = super.hitTest(point) else { return nil }

        if isFallbackHostMenu {
            let windowPoint: NSPoint = superview?.convert(point, to: nil) ?? convert(point, to: nil)
            if let rootView = resolvedSearchRoot(),
               containsMoreSpecificContextTarget(in: rootView, windowPoint: windowPoint) {
                return nil
            }
        }
        return hit
    }

    override func rightMouseDown(with event: NSEvent) {
        showContextMenu(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            showContextMenu(with: event)
            return
        }
        super.mouseDown(with: event)
    }

    private func showContextMenu(with event: NSEvent) {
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

    private func resolvedSearchRoot() -> NSView? {
        if let contentView = window?.contentView {
            return contentView
        }
        var current: NSView? = superview
        while let parent = current?.superview {
            current = parent
        }
        return current
    }

    private func containsMoreSpecificContextTarget(in root: NSView, windowPoint: NSPoint) -> Bool {
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if view === self || view.isHidden || view.alphaValue <= 0.001 {
                continue
            }
            if isSpecificContextTarget(view), viewContainsWindowPoint(view, windowPoint: windowPoint) {
                return true
            }
            if !view.subviews.isEmpty {
                stack.append(contentsOf: view.subviews)
            }
        }
        return false
    }

    private func isSpecificContextTarget(_ view: NSView) -> Bool {
        if let catcher = view as? PurahContextMenuCatcherView {
            return !catcher.isFallbackHostMenu
                && (!catcher.entries.isEmpty || catcher.entriesProvider != nil)
        }
        if let textView = view as? NSTextView {
            return textView.isEditable || textView.isSelectable
        }
        if view is PurahTerminalView {
            return true
        }
        return false
    }

    private func viewContainsWindowPoint(_ view: NSView, windowPoint: NSPoint) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor else { return false }
        let localPoint = view.convert(windowPoint, from: nil)
        guard view.bounds.contains(localPoint) else { return false }
        // On macOS 14+, `NSView.clipsToBounds` defaults to `false`, so `visibleRect`
        // can extend beyond `bounds`; intersecting guarantees the point lies both
        // within `bounds` and inside any clipping ancestor (`NSClipView` / scroll view).
        if view.window != nil {
            let clippedRect = view.bounds.intersection(view.visibleRect)
            return !clippedRect.isNull && clippedRect.contains(localPoint)
        }
        return true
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

    public weak var store: PurahWorkspaceStore?
    private var panel: NSPanel?
    private weak var boundStore: PurahWorkspaceStore?
    private weak var ownerView: NSView?
    internal var activeSession: PurahContextMenuSession?
    private var showGeneration: UInt64 = 0
    private var clickMonitor: Any?
    private var globalMonitor: Any?
    private var keyMonitor: Any?
    nonisolated(unsafe) private var fullScreenObserver: (any NSObjectProtocol)?

    private init() {
        fullScreenObserver = NotificationCenter.default.addObserver(
            forName: PurahWorkspaceStore.showInFullScreenSpacesDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let changedStore = note.object as? PurahWorkspaceStore
            MainActor.assumeIsolated {
                guard let self else { return }
                let targetStore = self.boundStore ?? self.store
                if let targetStore, let changedStore, changedStore !== targetStore {
                    return
                }
                let show = (targetStore ?? changedStore)?.showInFullScreenSpaces ?? true
                self.applyCollectionBehavior(showInFullScreenSpaces: show)
            }
        }
    }

    deinit {
        if let observer = fullScreenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func applyCollectionBehavior(showInFullScreenSpaces: Bool? = nil) {
        let enabled = showInFullScreenSpaces ?? (boundStore ?? store)?.showInFullScreenSpaces ?? true
        panel?.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(showInFullScreenSpaces: enabled)
    }

    internal var currentPanelCollectionBehavior: NSWindow.CollectionBehavior? {
        panel?.collectionBehavior
    }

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
        panel.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(
            showInFullScreenSpaces: (store ?? self.store)?.showInFullScreenSpaces ?? true
        )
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
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                    session.pushSubmenu(item)
                }
            }
            return true
        case .closeSubmenu:
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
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
        created.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(
            showInFullScreenSpaces: (boundStore ?? store)?.showInFullScreenSpaces ?? true
        )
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                PurahMenuSubmenuBackRow(
                    title: parent.title,
                    tokens: tokens,
                    rowHeight: rowHeight
                ) {
                    withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                        session.popSubmenu()
                    }
                }
            }
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(currentEntries) { entry in
                        switch entry {
                        case .item(let item):
                            row(item)
                        case .separator:
                            PurahMenuSeparator(tokens: tokens)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: width, height: resolvedHeight)
        .background {
            PurahMenuSurfaceBackground(
                shape: panelShape,
                tokens: tokens,
                placement: .behindWindow
            )
        }
        .clipShape(panelShape)
        .contentShape(panelShape)
        .onChange(of: resolvedHeight) { _, newHeight in
            onHeightChange?(newHeight)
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
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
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
            PurahMenuRowLabel(
                item: item,
                tokens: tokens,
                isHighlighted: isHighlighted
            )
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.45 : 1)
        .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : .isButton)
        .onHover(perform: onHoverChange)
    }
}
