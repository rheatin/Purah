// Sources/PurahUI/WindowViews/PassThroughHostingView.swift
import AppKit
import SwiftUI
import PurahCore

public final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    public let edge: MountEdge
    public let store: PurahWorkspaceStore
    private var trackingArea: NSTrackingArea?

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
        var activeDropdownScreenFrame: CGRect? = nil
        var cachedCardFrames: [CGRect] = []
        var cachedDropdownWindowFrame: CGRect? = nil
        var cachedLayoutItems: [ResolvedPodLayoutItem] = []
        var timestamp: TimeInterval = 0
    }
    private var cache = GeometrySnapshotCache()

    public init(rootView: Content, edge: MountEdge, store: PurahWorkspaceStore) {
        self.edge = edge
        self.store = store
        super.init(rootView: rootView)
        self.sizingOptions = []
    }

    public required init(rootView: Content) {
        self.edge = .right
        self.store = PurahWorkspaceStore()
        super.init(rootView: rootView)
        self.sizingOptions = []
    }

    @MainActor public required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.trackingArea = area
    }

    private func updateCacheIfNeeded() {
        let now = CACurrentMediaTime()
        let hoveredId = store.hoveredPodId
        let activeItemId = store.activeDrawerItemId
        let activePodId = store.activeDrawerPodId
        let pinned = store.pinnedDrawerItemIds
        let isBreathing = store.isDynamicBreathingEnabled
        let page = store.currentRailPage(for: edge)
        let dropdownScreenFrame = store.activeDropdownScreenFrame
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
            || cache.activeDropdownScreenFrame != dropdownScreenFrame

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
        let layout = store.resolvedPhysicalLayout(for: edge, totalHeight: totalH)
        let dropdownWindowFrame = dropdownScreenFrame.flatMap { screenFrame in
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
            activeDropdownScreenFrame: dropdownScreenFrame,
            cachedCardFrames: frames,
            cachedDropdownWindowFrame: dropdownWindowFrame,
            cachedLayoutItems: layout,
            timestamp: now
        )
    }

    public func isPointInInteractiveDrawer(_ point: NSPoint) -> Bool {
        guard !store.isRailsFrozen else { return false }
        updateCacheIfNeeded()
        return cache.cachedCardFrames.contains(where: { $0.contains(point) })
            || cache.cachedDropdownWindowFrame?.contains(point) == true
    }

    public override func scrollWheel(with event: NSEvent) {
        guard !store.isRailsFrozen else {
            super.scrollWheel(with: event)
            return
        }
        let winPoint = event.locationInWindow
        if isSculptStripMode {
            let isInsideSculptStrip = RailSpatialEngine.isPointInsideSculptorStrip(winPoint, bounds: bounds, edge: edge)
            if isInsideSculptStrip {
                if let panel = self.window as? NSPanel {
                    panel.ignoresMouseEvents = false
                }
                super.scrollWheel(with: event)
            } else if let panel = self.window as? NSPanel {
                panel.ignoresMouseEvents = true
            }
            return
        }

        if isPointInInteractiveDrawer(winPoint) {
            if let panel = self.window as? NSPanel {
                panel.ignoresMouseEvents = false
            }
            super.scrollWheel(with: event)
        } else {
            // Cursor in transparent region outside cards: do not swallow scroll events, switch to click-through immediately
            if let panel = self.window as? NSPanel {
                panel.ignoresMouseEvents = true
            }
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard !store.isRailsFrozen else {
            super.rightMouseDown(with: event)
            return
        }
        let winPoint = event.locationInWindow
        if isPointInInteractiveDrawer(winPoint) {
            super.rightMouseDown(with: event)
        } else {
            // Cursor in transparent region outside cards: do not intercept context menus, switch to click-through immediately
            if let panel = self.window as? NSPanel {
                panel.ignoresMouseEvents = true
            }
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

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !store.isRailsFrozen else { return }

        // Forward to mouse monitor for unified hover-dwell, push-force, and exit-grace evaluation
        store.onLocalMouseMove?(event)

        let winPoint = event.locationInWindow
        if isSculptStripMode {
            let isInsideSculptStrip = RailSpatialEngine.isPointInsideSculptorStrip(winPoint, bounds: bounds, edge: edge)
            if let panel = self.window as? NSPanel {
                panel.ignoresMouseEvents = !isInsideSculptStrip
            }
            return
        }

        guard !isLeftButtonHeld else { return }

        let barW: CGFloat = max(CGFloat(store.railBarWidth), 4.0)
        let isOnRail = (edge == .right) ? (winPoint.x >= bounds.maxX - barW) : (winPoint.x <= bounds.minX + barW)
        let isInsideCard = isPointInInteractiveDrawer(winPoint)

        if let panel = self.window as? NSPanel {
            if isOnRail || isInsideCard {
                if panel.ignoresMouseEvents {
                    panel.ignoresMouseEvents = false
                }
            } else {
                // When cursor leaves cards and rails into transparent empty space:
                // Switch window to ignoresMouseEvents = true so scroll, right-click, and taps pass 100% through to underlying apps
                if !panel.ignoresMouseEvents {
                    panel.ignoresMouseEvents = true
                }
            }
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)

        // A drag in flight leaves the panel; the monitor keeps the rail awake instead.
        guard !isLeftButtonHeld else { return }

        let mouseLoc = NSEvent.mouseLocation
        if let win = self.window, win.frame.contains(mouseLoc) {
            let winPoint = win.convertPoint(fromScreen: mouseLoc)
            if isSculptStripMode {
                if RailSpatialEngine.isPointInsideSculptorStrip(winPoint, bounds: bounds, edge: edge) {
                    return
                }
            } else {
                let barW: CGFloat = max(CGFloat(store.railBarWidth), 4.0)
                let isOnRail = (edge == .right) ? (winPoint.x >= bounds.maxX - barW) : (winPoint.x <= bounds.minX + barW)
                if isOnRail || isPointInInteractiveDrawer(winPoint) {
                    return
                }
            }
        }

        if let panel = self.window as? NSPanel {
            if !panel.ignoresMouseEvents {
                panel.ignoresMouseEvents = true
            }
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !store.isRailsFrozen else { return nil }
        let bounds = self.bounds
        if isSculptStripMode {
            if RailSpatialEngine.isPointInsideSculptorStrip(point, bounds: bounds, edge: edge) {
                if let panel = self.window as? NSPanel, panel.ignoresMouseEvents {
                    panel.ignoresMouseEvents = false
                }
                return super.hitTest(point)
            }
            return nil
        }

        updateCacheIfNeeded()

        let barW: CGFloat = max(CGFloat(store.railBarWidth), 4.0)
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

        let isOnRail = (edge == .right) ? (point.x >= bounds.maxX - barW) : (point.x <= bounds.minX + barW)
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
