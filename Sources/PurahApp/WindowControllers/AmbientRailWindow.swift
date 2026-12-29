// Sources/PurahApp/WindowControllers/AmbientRailWindow.swift
import AppKit
import SwiftUI
import Observation
import PurahCore
import PurahUI

@MainActor
public final class AmbientRailWindow: NSPanel {
    public static let maxCanvasWidth = PurahRailCanvas.maxWidth
    public static let compactCanvasWidth = PurahRailCanvas.compactWidth
    public static let alertCanvasWidth = PurahRailCanvas.alertWidth

    public override var canBecomeKey: Bool {
        true // Allow key window status for text editing in notes
    }

    public override var canBecomeMain: Bool {
        false
    }

    private let edge: MountEdge
    private weak var targetScreen: NSScreen?
    public weak var coordinator: ScreenEdgeCoordinator?
    public private(set) var targetDisplayID: CGDirectDisplayID
    private var lastKnownVisibleRect: NSRect
    private let store: PurahWorkspaceStore
    public private(set) var isExpanded: Bool = false

    public init(edge: MountEdge, screen: NSScreen, store: PurahWorkspaceStore) {
        self.edge = edge
        self.targetScreen = screen
        self.targetDisplayID = DisplaySelector.displayID(for: screen)
        let visibleRect = screen.visibleFrame
        self.lastKnownVisibleRect = visibleRect
        self.store = store

        // Coordinate positioning:
        // Starts in the smallest canvas the current alert state needs. A quiet
        // docked rail stays at 28pt; an already-alerting rail gets the halo
        // budget from its first frame.
        let initialWidth = PurahRailCanvas.width(
            isExpanded: false,
            isAlerting: store.isAnyRailAlerting(on: edge)
        )
        let x = (edge == .left) ? visibleRect.minX : (visibleRect.maxX - initialWidth)
        let frame = NSRect(x: x, y: visibleRect.minY, width: initialWidth, height: visibleRect.height)

        super.init(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.hidesOnDeactivate = false
        self.canHide = false
        self.ignoresMouseEvents = true // Pass-through by default when docked
        self.acceptsMouseMovedEvents = true // Enable local .mouseMoved event dispatch for edge tracking
        self.collectionBehavior = store.overlayCollectionBehavior

        let rootView = AmbientRailStripView(edge: edge, store: store)
            .ignoresSafeArea()
        let hostingView = PassThroughHostingView(rootView: rootView, edge: edge, store: store)
        hostingView.wantsLayer = true
        self.contentView = hostingView
        armAlertCanvasObservation()
    }

    public func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        self.isExpanded = expanded
        updateFrame(display: true)
        if expanded, !self.ignoresMouseEvents {
            (contentView as? any PurahHoverPrimableView)?.primeHoverTrackingIfNeeded(at: nil)
        } else if !expanded {
            (contentView as? any PurahHoverPrimableView)?.teardownPrimedHoverTracking()
        }
    }

    public func applyCollectionBehavior() {
        let target = store.overlayCollectionBehavior
        if self.collectionBehavior != target {
            self.collectionBehavior = target
        }
    }

    /// Ensures this ambient rail is registered on the active Space and ordered front.
    ///
    /// When WindowServer/SkyLight strands a `.canJoinAllSpaces` panel on an older Space
    /// across display sleep, screen lock, or Space transitions, AppKit may short-circuit
    /// reassigning an equal `collectionBehavior`. Briefly resetting to `[.stationary, .ignoresCycle]`
    /// before re-applying the target behavior forces SkyLight to re-register Space membership,
    /// and `orderFrontRegardless()` surfaces the panel even while Purah is inactive.
    public func ensureVisibleOnActiveSpace(forceRejoinSpaces: Bool = false) {
        let target = store.overlayCollectionBehavior
        let needsSpaceRejoin = forceRejoinSpaces || !self.isOnActiveSpace || !self.isVisible
        if needsSpaceRejoin {
            self.collectionBehavior = [.stationary, .ignoresCycle]
            self.collectionBehavior = target
            self.orderFrontRegardless()
        } else {
            applyCollectionBehavior()
            if !self.isVisible {
                self.orderFrontRegardless()
            }
        }
    }

    public func updateFrame(display: Bool = true) {
        let resolvedScreen: NSScreen? = targetScreen
            ?? (targetDisplayID != 0
                ? NSScreen.screens.first(where: { DisplaySelector.displayID(for: $0) == targetDisplayID })
                : nil)
        if let resolvedScreen {
            targetScreen = resolvedScreen
            lastKnownVisibleRect = resolvedScreen.visibleFrame
        }
        let visibleRect = resolvedScreen?.visibleFrame ?? lastKnownVisibleRect
        let targetWidth = PurahRailCanvas.width(
            isExpanded: isExpanded,
            isAlerting: store.isAnyRailAlerting(on: edge)
        )
        let x = (edge == .left) ? visibleRect.minX : (visibleRect.maxX - targetWidth)
        let newFrame = NSRect(x: x, y: visibleRect.minY, width: targetWidth, height: visibleRect.height)
        if self.frame != newFrame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.setFrame(newFrame, display: display)
            self.contentView?.needsLayout = true
            self.contentView?.layoutSubtreeIfNeeded()
            CATransaction.commit()
        }
    }

    /// Observation is one-shot, so each alert-state change re-arms it after
    /// applying the new canvas width. The window stays click-through throughout.
    private func armAlertCanvasObservation() {
        withObservationTracking {
            _ = store.isAnyRailAlerting(on: edge)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateFrame(display: true)
                self.armAlertCanvasObservation()
            }
        }
    }

    public func setInteractive(_ interactive: Bool) {
        let shouldIgnore = !interactive
        if self.ignoresMouseEvents != shouldIgnore {
            self.ignoresMouseEvents = shouldIgnore
            if interactive {
                (contentView as? any PurahHoverPrimableView)?.primeHoverTrackingIfNeeded(at: nil)
            } else {
                (contentView as? any PurahHoverPrimableView)?.teardownPrimedHoverTracking()
            }
        }
    }

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            if !self.isKeyWindow {
                self.makeKey()
            }
        }
        super.sendEvent(event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        if event.keyCode == 53 {
            if EdgeMouseMonitor.dispatchEscape(
                store: store,
                coordinator: coordinator,
                firstResponder: self.firstResponder
            ) {
                return true
            }
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let responder = self.firstResponder
        let responderType = responder.map { String(describing: type(of: $0)) } ?? ""
        let isTerminalResponder = responderType.contains("Terminal")
        let isTextInputResponder = (responder is NSTextView) || (responder is NSTextField)
        let hasMarkedIMEDraft = (responder as? any NSTextInputClient)?.hasMarkedText() == true

        // ⌘⇧P: Pin / unpin the active drawer or stepped chip cleanly from the keyboard.
        if flags == [.command, .shift] && chars == "p" && !isTerminalResponder {
            if Self.toggleActiveDrawerPin(in: store) {
                return true
            }
        }

        // ⌥⌘↑ / ⌥⌘↓: Step smoothly between mounted pods on this rail without stealing editor arrows.
        if flags == [.command, .option] && (event.keyCode == 126 || event.keyCode == 125)
            && !isTerminalResponder && !hasMarkedIMEDraft {
            let delta = (event.keyCode == 126) ? -1 : 1
            if stepAdjacentPod(delta: delta) {
                return true
            }
        }

        if flags == .command {
            switch chars {
            case "w":
                // Close active unpinned drawer (Terminal owns ⌘W to close its tabs).
                if !isTerminalResponder {
                    if Self.closeActiveDrawerIfUnpinned(in: store, coordinator: coordinator) {
                        return true
                    }
                    if store.isPendingDrawerActivation(on: edge) {
                        withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.drawerExit)) {
                            store.dismissActiveDrawer()
                        }
                        return true
                    }
                }
            case "[", "]":
                // Flip rail pages when multi-page pagination is active and no text/terminal responder is editing.
                if !isTerminalResponder && !isTextInputResponder {
                    let pages = store.paginatedPods(for: edge, totalHeight: Double(frame.height))
                    if pages.count > 1 {
                        let delta = (chars == "[") ? -1 : 1
                        if let activeEdge = store.activePod?.edge, let coordinator {
                            coordinator.dismissDrawer(for: activeEdge)
                        } else if store.activeDrawerPodId != nil || store.activeDrawerItemId != nil {
                            withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.drawerExit)) {
                                store.dismissActiveDrawer()
                            }
                        }
                        withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.pageFlip)) {
                            store.cycleRailPage(for: edge, delta: delta)
                        }
                        store.triggerControlHaptic(.alignment)
                        return true
                    }
                }
            case "c":
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self) { return true }
            case "v":
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return true }
            case "x":
                if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return true }
            case "a":
                if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return true }
            case "z":
                if NSApp.sendAction(Selector(("undo:")), to: nil, from: self) { return true }
            default:
                break
            }
        } else if flags == [.command, .shift] && chars == "z" {
            if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
        }

        return super.performKeyEquivalent(with: event)
    }

    @discardableResult
    internal static func toggleActiveDrawerPin(in store: PurahWorkspaceStore) -> Bool {
        guard let activeId = store.activeDrawerItemId ?? store.activeDrawerPodId else { return false }
        withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.pin)) {
            store.togglePinItem(id: activeId)
        }
        store.triggerControlHaptic(.alignment)
        return true
    }

    @discardableResult
    internal static func closeActiveDrawerIfUnpinned(in store: PurahWorkspaceStore, coordinator: ScreenEdgeCoordinator? = nil) -> Bool {
        let activeId = store.activeDrawerItemId ?? store.activeDrawerPodId
        let hasActiveUnpinned = activeId.map { !store.isItemPinned(id: $0) } ?? false
        if hasActiveUnpinned {
            if let activeEdge = store.activePod?.edge, let coordinator {
                coordinator.dismissDrawer(for: activeEdge)
            } else {
                withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.drawerExit)) {
                    store.dismissActiveDrawer()
                }
            }
            return true
        }
        return false
    }

    private func stepAdjacentPod(delta: Int) -> Bool {
        let layoutItems = store.resolvedPhysicalLayout(for: edge, totalHeight: Double(max(frame.height, 400)))
        guard layoutItems.count > 1 else { return false }
        let currentPodId = store.activeDrawerPodId ?? store.activePod?.id
        let nextIndex: Int
        if let currentPodId, let idx = layoutItems.firstIndex(where: { $0.pod.id == currentPodId }) {
            nextIndex = (idx + delta + layoutItems.count) % layoutItems.count
        } else {
            nextIndex = delta >= 0 ? 0 : layoutItems.count - 1
        }
        let targetPod = layoutItems[nextIndex].pod
        coordinator?.expandCanvas(for: edge)
        coordinator?.setInteractive(true, for: edge)
        store.activateDrawer(podId: targetPod.id)
        store.triggerControlHaptic(.alignment)
        return true
    }

    public func relocate(to screen: NSScreen) {
        self.targetScreen = screen
        self.targetDisplayID = DisplaySelector.displayID(for: screen)
        self.lastKnownVisibleRect = screen.visibleFrame
        updateFrame(display: true)
        ensureVisibleOnActiveSpace(forceRejoinSpaces: !self.isOnActiveSpace)
    }
}
