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
            if store.isLiveRailEditingMode {
                store.setLiveRailEditingMode(false)
                return true
            }
            let responderType = self.firstResponder.map { String(describing: type(of: $0)) } ?? ""
            let hasActiveOrPendingDrawer = store.activeDrawerPodId != nil
                || store.activeDrawerItemId != nil
                || store.isPendingDrawerActivation(on: .left)
                || store.isPendingDrawerActivation(on: .right)
            if !responderType.contains("Terminal") && hasActiveOrPendingDrawer {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.92)) {
                    store.dismissActiveDrawer()
                }
                return true
            }
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if flags == .command {
            switch chars {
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

    public func relocate(to screen: NSScreen) {
        self.targetScreen = screen
        self.targetDisplayID = DisplaySelector.displayID(for: screen)
        self.lastKnownVisibleRect = screen.visibleFrame
        applyCollectionBehavior()
        updateFrame(display: true)
    }
}
