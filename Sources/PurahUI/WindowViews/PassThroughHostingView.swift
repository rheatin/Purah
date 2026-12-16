// Sources/PurahUI/WindowViews/PassThroughHostingView.swift
import AppKit
import SwiftUI
import PurahCore

@MainActor
public protocol PurahHoverPrimableView: AnyObject {
    func primeHoverTrackingIfNeeded(at windowPoint: NSPoint?)
    func teardownPrimedHoverTracking()
}

private final class PassThroughTrackingProxy: NSResponder {
    var onMouseMoved: ((NSEvent) -> Void)?
    var onMouseExited: ((NSEvent) -> Void)?

    override func mouseMoved(with event: NSEvent) {
        onMouseMoved?(event)
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?(event)
    }
}

public final class PassThroughHostingView<Content: View>: NSHostingView<Content>, PurahHoverPrimableView {
    public let edge: MountEdge
    public let store: PurahWorkspaceStore
    private let trackingProxy = PassThroughTrackingProxy()
    private var trackingArea: NSTrackingArea?
    private var isHostHoverPrimed: Bool = false

    // High-performance geometry snapshot cache to eliminate redundant layout solvers on hitTest
    private struct GeometrySnapshotCache {
        var layoutRevision: UInt64 = 0
        var boundsSize: CGSize = .zero
        var hoveredPodId: String? = nil
        var activeDrawerItemId: String? = nil
        var activeDrawerPodId: String? = nil
        var pinnedItemIds: Set<String> = []
        var isDynamicBreathingEnabled: Bool = true
        var pageCount: Int = 0
        var isBreathingActive: Bool = false
        var currentRailPage: Int = 0
        var isPendingActivation: Bool = false
        var activeDropdownScreenFrame: CGRect? = nil
        var activePreviewScreenFrame: CGRect? = nil
        var activeContextMenuScreenFrame: CGRect? = nil
        var cachedCardFrames: [CGRect] = []
        var cachedPendingCardFrame: CGRect? = nil
        var cachedDropdownWindowFrame: CGRect? = nil
        var cachedPreviewWindowFrame: CGRect? = nil
        var cachedContextMenuWindowFrame: CGRect? = nil
        var cachedLayoutItems: [ResolvedPodLayoutItem] = []
        var timestamp: TimeInterval = 0
    }
    private var cache = GeometrySnapshotCache()

    public init(rootView: Content, edge: MountEdge, store: PurahWorkspaceStore) {
        self.edge = edge
        self.store = store
        super.init(rootView: rootView)
        self.sizingOptions = []
        configureTrackingProxy()
    }

    public required init(rootView: Content) {
        self.edge = .right
        self.store = PurahWorkspaceStore()
        super.init(rootView: rootView)
        self.sizingOptions = []
        configureTrackingProxy()
    }

    @MainActor public required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureTrackingProxy() {
        trackingProxy.onMouseMoved = { [weak self] event in
            self?.handlePassThroughMouseMoved(with: event)
        }
        trackingProxy.onMouseExited = { [weak self] event in
            self?.handlePassThroughMouseExited(with: event)
        }
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: trackingProxy,
            userInfo: nil
        )
        addTrackingArea(area)
        self.trackingArea = area
    }

    public func primeHoverTrackingIfNeeded(at windowPoint: NSPoint? = nil) {
        guard let win = self.window, !win.ignoresMouseEvents else { return }
        let winPoint = windowPoint ?? win.mouseLocationOutsideOfEventStream
        guard bounds.contains(convert(winPoint, from: nil)) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let windowNumber = win.windowNumber
        let needsHostPrime = !isHostHoverPrimed

        func walk(_ view: NSView) {
            let trackable = view as? any PurahActiveHoverTrackable
            let shouldPrimeView = if let trackable {
                !trackable.isPointerInside
            } else {
                needsHostPrime
            }
            if shouldPrimeView {
                for area in view.trackingAreas {
                    if area.owner === trackingProxy { continue }
                    guard area.options.contains(.activeAlways),
                          area.options.contains(.mouseEnteredAndExited) else {
                        continue
                    }
                    let effectiveRect = area.options.contains(.inVisibleRect) ? view.bounds.intersection(view.visibleRect) : area.rect
                    guard !effectiveRect.isEmpty else { continue }
                    let winRect = view.convert(effectiveRect, to: nil)
                    guard winRect.contains(winPoint) else { continue }

                    if let enterEvent = NSEvent.enterExitEvent(
                        with: .mouseEntered,
                        location: winPoint,
                        modifierFlags: [],
                        timestamp: now,
                        windowNumber: windowNumber,
                        context: nil,
                        eventNumber: 0,
                        trackingNumber: 0,
                        userData: nil
                    ) {
                        (area.owner as? NSResponder)?.mouseEntered(with: enterEvent)
                    }
                }
            }
            for sub in view.subviews {
                walk(sub)
            }
        }
        walk(self)
        isHostHoverPrimed = true
    }

    public func teardownPrimedHoverTracking() {
        func resetTrackables(_ view: NSView) {
            if let trackable = view as? any PurahActiveHoverTrackable, trackable.isPointerInside {
                trackable.resetHoverState()
            }
            for sub in view.subviews {
                resetTrackables(sub)
            }
        }
        resetTrackables(self)

        guard isHostHoverPrimed else { return }
        isHostHoverPrimed = false
        let win = self.window
        let winPoint = win?.mouseLocationOutsideOfEventStream ?? NSPoint(x: -1, y: -1)
        let now = ProcessInfo.processInfo.systemUptime
        let windowNumber = win?.windowNumber ?? 0

        for area in self.trackingAreas {
            if area.owner === trackingProxy { continue }
            guard area.options.contains(.activeAlways),
                  area.options.contains(.mouseEnteredAndExited) else {
                continue
            }
            if let exitEvent = NSEvent.enterExitEvent(
                with: .mouseExited,
                location: winPoint,
                modifierFlags: [],
                timestamp: now,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            ) {
                (area.owner as? NSResponder)?.mouseExited(with: exitEvent)
            }
        }
    }

    private func setPanelIgnoresMouseEvents(_ shouldIgnore: Bool, at windowPoint: NSPoint? = nil) {
        guard let panel = self.window as? NSPanel else { return }
        guard panel.ignoresMouseEvents != shouldIgnore else { return }
        panel.ignoresMouseEvents = shouldIgnore
        if shouldIgnore {
            teardownPrimedHoverTracking()
        } else {
            primeHoverTrackingIfNeeded(at: windowPoint)
        }
    }

    private func updateCacheIfNeeded() {
        let now = CACurrentMediaTime()
        let hoveredId = store.hoveredPodId
        let activeItemId = store.activeDrawerItemId
        let activePodId = store.activeDrawerPodId
        let pinned = store.pinnedDrawerItemIds
        let isBreathing = store.isDynamicBreathingEnabled
        let page = store.currentRailPage(for: edge)
        let isPending = store.isPendingDrawerActivation(on: edge)
        let dropdownScreenFrame = store.activeDropdownScreenFrame
        let previewScreenFrame = store.activePreviewScreenFrame
        let contextMenuScreenFrame = store.activeContextMenuScreenFrame
        let totalH = Double(bounds.height)
        let revision = store.layoutRevision

        // Geometry inputs that drive pagination/layout. When they are
        // unchanged, pageCount and isBreathingActive are pure functions of
        // this key, so cursor moves can reuse the cached values instead of
        // re-running the pagination solver.
        let geometryChanged = cache.layoutRevision != revision
            || cache.boundsSize != bounds.size
            || cache.isDynamicBreathingEnabled != isBreathing
            || cache.currentRailPage != page
        let interactionChanged = cache.hoveredPodId != hoveredId
            || cache.activeDrawerItemId != activeItemId
            || cache.activeDrawerPodId != activePodId
            || cache.pinnedItemIds != pinned
            || cache.isPendingActivation != isPending
            || cache.activeDropdownScreenFrame != dropdownScreenFrame
            || cache.activePreviewScreenFrame != previewScreenFrame
            || cache.activeContextMenuScreenFrame != contextMenuScreenFrame

        // If bounds and active/pinned state are unchanged, throttle layout re-evaluation to 35ms (approx 30Hz)
        if !geometryChanged, !interactionChanged, (now - cache.timestamp) < 0.035 {
            return
        }

        let pageCount = geometryChanged
            ? store.paginatedPods(for: edge, totalHeight: totalH).count
            : cache.pageCount
        let airIsBreathing = geometryChanged
            ? store.isBreathingActive(for: edge, totalHeight: totalH)
            : cache.isBreathingActive

        let windowW = Double(bounds.width)
        let frames = store.activeDrawerCardFrames(for: edge, totalHeight: totalH, windowWidth: windowW)
        let pendingFrame = isPending
            ? store.pendingActivationCardFrame(for: edge, totalHeight: totalH, windowWidth: windowW)
            : nil
        let layout = store.resolvedPhysicalLayout(for: edge, totalHeight: totalH)
        let dropdownWindowFrame = dropdownScreenFrame.flatMap { screenFrame in
            window?.convertFromScreen(screenFrame)
        }
        let previewWindowFrame = previewScreenFrame.flatMap { screenFrame in
            window?.convertFromScreen(screenFrame)
        }
        let contextMenuWindowFrame = contextMenuScreenFrame.flatMap { screenFrame in
            window?.convertFromScreen(screenFrame)
        }

        cache = GeometrySnapshotCache(
            layoutRevision: revision,
            boundsSize: bounds.size,
            hoveredPodId: hoveredId,
            activeDrawerItemId: activeItemId,
            activeDrawerPodId: activePodId,
            pinnedItemIds: pinned,
            isDynamicBreathingEnabled: isBreathing,
            pageCount: pageCount,
            isBreathingActive: airIsBreathing,
            currentRailPage: page,
            isPendingActivation: isPending,
            activeDropdownScreenFrame: dropdownScreenFrame,
            activePreviewScreenFrame: previewScreenFrame,
            activeContextMenuScreenFrame: contextMenuScreenFrame,
            cachedCardFrames: frames,
            cachedPendingCardFrame: pendingFrame,
            cachedDropdownWindowFrame: dropdownWindowFrame,
            cachedPreviewWindowFrame: previewWindowFrame,
            cachedContextMenuWindowFrame: contextMenuWindowFrame,
            cachedLayoutItems: layout,
            timestamp: now
        )
    }

    public func isPointInInteractiveDrawer(_ point: NSPoint) -> Bool {
        guard !store.isRailsFrozen else { return false }
        updateCacheIfNeeded()
        return RailSpatialEngine.containsInteractivePoint(
            point,
            cardFrames: cache.cachedCardFrames,
            pendingCardFrame: cache.cachedPendingCardFrame,
            dropdownFrame: cache.cachedDropdownWindowFrame,
            previewFrame: cache.cachedPreviewWindowFrame,
            contextMenuFrame: cache.cachedContextMenuWindowFrame
        )
    }

    public override func scrollWheel(with event: NSEvent) {
        guard !store.isRailsFrozen else {
            super.scrollWheel(with: event)
            return
        }
        let winPoint = event.locationInWindow
        if isSculptStripMode {
            if isPointInSculptInteractiveRegion(winPoint) {
                setPanelIgnoresMouseEvents(false, at: winPoint)
                super.scrollWheel(with: event)
            } else {
                setPanelIgnoresMouseEvents(true)
            }
            return
        }

        if isPointInInteractiveDrawer(winPoint) {
            setPanelIgnoresMouseEvents(false, at: winPoint)
            super.scrollWheel(with: event)
        } else {
            // Cursor in transparent region outside cards: do not swallow scroll events, switch to click-through immediately
            setPanelIgnoresMouseEvents(true)
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard !store.isRailsFrozen else {
            super.rightMouseDown(with: event)
            return
        }
        let winPoint = event.locationInWindow
        if isSculptStripMode {
            if isPointInSculptInteractiveRegion(winPoint) {
                setPanelIgnoresMouseEvents(false, at: winPoint)
                super.rightMouseDown(with: event)
            } else {
                setPanelIgnoresMouseEvents(true)
            }
            return
        }
        if isPointInInteractiveDrawer(winPoint) {
            super.rightMouseDown(with: event)
        } else {
            // Cursor in transparent region outside cards: do not intercept context menus, switch to click-through immediately
            setPanelIgnoresMouseEvents(true)
        }
    }

    /// True from the moment the left button goes down until it comes back up.
    ///
    /// A drag session emits no `mouseMoved`, so the hit-test writes in `mouseMoved` /`mouseExited`
    /// would win against `EdgeMouseMonitor`'s per-frame `setInteractive(true)` and the panel would
    /// fall back to click-through exactly when a payload is inbound. While the button is held the
    /// monitor owns interactivity instead.
    private var isLeftButtonHeld: Bool {
        NSEvent.pressedMouseButtons & 0x1 != 0
    }

    private var isSculptStripMode: Bool {
        store.isLiveRailEditingMode
            && !store.isRehearsingBreathingInSculptor
            && !store.isOnboardingGuideShowingAmbientRail
    }

    private func isPointInSculptInteractiveRegion(_ point: NSPoint) -> Bool {
        if RailSpatialEngine.isPointInsideSculptorStrip(point, bounds: bounds, edge: edge) {
            return true
        }
        if store.activeDropdownScreenFrame != nil || store.activeContextMenuScreenFrame != nil {
            updateCacheIfNeeded()
            return RailSpatialEngine.containsInteractivePoint(
                point,
                cardFrames: [],
                dropdownFrame: cache.cachedDropdownWindowFrame,
                contextMenuFrame: cache.cachedContextMenuWindowFrame
            )
        }
        return false
    }

    public override func mouseMoved(with event: NSEvent) {
        if !isHostHoverPrimed {
            primeHoverTrackingIfNeeded(at: event.locationInWindow)
        }
        super.mouseMoved(with: event)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
    }

    private func handlePassThroughMouseMoved(with event: NSEvent) {
        guard !store.isRailsFrozen else { return }

        // Forward to mouse monitor for unified hover-dwell, push-force, and exit-grace evaluation
        store.onLocalMouseMove?(event)

        let winPoint = event.locationInWindow
        if isSculptStripMode {
            let isInsideInteractive = isPointInSculptInteractiveRegion(winPoint)
            setPanelIgnoresMouseEvents(!isInsideInteractive, at: winPoint)
            if isInsideInteractive, !isHostHoverPrimed {
                primeHoverTrackingIfNeeded(at: winPoint)
            }
            return
        }

        guard !isLeftButtonHeld else { return }

        let barW: CGFloat = max(CGFloat(store.railBarWidth), 4.0)
        let isOnRail = (edge == .right) ? (winPoint.x >= bounds.maxX - barW) : (winPoint.x <= bounds.minX + barW)
        let isInsideCard = isPointInInteractiveDrawer(winPoint)

        if isOnRail || isInsideCard {
            setPanelIgnoresMouseEvents(false, at: winPoint)
            if !isHostHoverPrimed {
                primeHoverTrackingIfNeeded(at: winPoint)
            }
        } else {
            // When cursor leaves cards and rails into transparent empty space:
            // Switch window to ignoresMouseEvents = true so scroll, right-click, and taps pass 100% through to underlying apps
            setPanelIgnoresMouseEvents(true)
        }
    }

    private func handlePassThroughMouseExited(with event: NSEvent) {
        // A drag in flight leaves the panel; the monitor keeps the rail awake instead.
        guard !isLeftButtonHeld else { return }

        let mouseLoc = NSEvent.mouseLocation
        if let win = self.window {
            let winPoint = win.convertPoint(fromScreen: mouseLoc)
            if isSculptStripMode {
                if isPointInSculptInteractiveRegion(winPoint) {
                    return
                }
            } else {
                let barW: CGFloat = max(CGFloat(store.railBarWidth), 4.0)
                let isOnRail = win.frame.contains(mouseLoc)
                    && ((edge == .right) ? (winPoint.x >= bounds.maxX - barW) : (winPoint.x <= bounds.minX + barW))
                if isOnRail || isPointInInteractiveDrawer(winPoint) {
                    return
                }
            }
        }

        if let panel = self.window as? NSPanel, !panel.ignoresMouseEvents {
            setPanelIgnoresMouseEvents(true)
        } else {
            teardownPrimedHoverTracking()
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !store.isRailsFrozen else { return nil }
        let bounds = self.bounds
        if isSculptStripMode {
            if isPointInSculptInteractiveRegion(point) {
                setPanelIgnoresMouseEvents(false)
                return super.hitTest(point)
            }
            return nil
        }

        updateCacheIfNeeded()

        let barW: CGFloat = max(CGFloat(store.railBarWidth), 4.0)
        let isRailDragActive = store.dragHoveredPodId != nil || store.isRailDragInteractive(on: edge)
        let effectiveRailHitW: CGFloat = isRailDragActive ? max(barW, 28.0) : barW
        let totalH = Double(bounds.height)
        let currentWindowY = totalH - Double(point.y)

        if RailSpatialEngine.isPointOverPagePortal(
            point,
            bounds: bounds,
            edge: edge,
            railBarWidth: barW,
            pageCount: cache.pageCount
        ) {
            return super.hitTest(point)
        }

        let isOnRail = (edge == .right)
            ? (point.x >= bounds.maxX - effectiveRailHitW)
            : (point.x <= bounds.minX + effectiveRailHitW)
        if isOnRail {
            // Only capture if physically over an actual pod on the rail (not in empty margins or corners!)
            let isOverPod = cache.cachedLayoutItems.contains(where: { item in
                let topY = item.startY
                let actualSpan = RailSpatialEngine.occupiedSpan(for: item, store: store, isBreathing: cache.isBreathingActive)
                return currentWindowY >= topY && currentWindowY <= topY + actualSpan
            })
            if isOverPod {
                return super.hitTest(point)
            }
        }

        if isPointInInteractiveDrawer(point) {
            return super.hitTest(point)
        }

        // Outside drawer and rail: return nil for 100% pass-through
        return nil
    }
}
