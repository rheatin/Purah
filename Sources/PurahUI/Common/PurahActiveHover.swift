// Sources/PurahUI/Common/PurahActiveHover.swift
import AppKit
import SwiftUI

public extension View {
    /// Observes pointer hover using a dedicated `.activeAlways` AppKit `NSTrackingArea`.
    ///
    /// SwiftUI's `.onHover` depends on `NSHostingView`'s tracking session being primed with
    /// `mouseEntered`, which can be skipped in inactive `LSUIElement` non-activating panels
    /// when `ignoresMouseEvents` flips `true -> false` under the cursor. This modifier installs
    /// a zero-hit-test `NSView` overlay that fires cleanly on `mouseEntered`, `mouseMoved`,
    /// `mouseExited`, and post-layout `updateTrackingAreas` checks without intercepting clicks
    /// or drags.
    func onPurahHover(perform action: @escaping (Bool) -> Void) -> some View {
        overlay(PurahActiveHoverInstaller(onHover: action))
    }
}

private struct PurahActiveHoverInstaller: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> PurahActiveHoverNSView {
        let view = PurahActiveHoverNSView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ nsView: PurahActiveHoverNSView, context: Context) {
        nsView.onHover = onHover
    }

    static func dismantleNSView(_ nsView: PurahActiveHoverNSView, coordinator: ()) {
        nsView.dismantle()
    }
}

@MainActor
protocol PurahActiveHoverTrackable: AnyObject {
    var isPointerInside: Bool { get }
    func resetHoverState()
}

/// Shared guard that suppresses hover enter/move callbacks while an enclosing drawer
/// is actively sliding horizontally out of or back into the screen bezel via
/// `.transition(.move(edge:))`. Without this guard, sliding cards sweep across a
/// stationary cursor resting on the 4–12pt rail trigger bar for ~140ms (>120ms preview
/// dwell) and pop up spurious hover previews.
@MainActor
internal struct PurahBezelSlideHoverGate {
    private var lastWindowOriginX: CGFloat?
    private var lastSampleTime: TimeInterval = 0
    private var settledAt: TimeInterval = 0

    private static let slideDeltaThreshold: CGFloat = 1.0
    private static let recentSampleWindow: TimeInterval = 0.12
    private static let slideCooldown: TimeInterval = 0.045

    mutating func isSettled(for view: NSView, in win: NSWindow) -> Bool {
        let winRect = view.convert(view.bounds, to: nil)
        let contentWidth = win.contentView?.bounds.width ?? win.frame.width
        guard winRect.width > 0, contentWidth > 0 else { return false }

        let now = ProcessInfo.processInfo.systemUptime
        if winRect.minX < -0.5 || winRect.maxX > contentWidth + 0.5 {
            lastWindowOriginX = winRect.minX
            lastSampleTime = now
            settledAt = now + Self.slideCooldown
            return false
        }

        if let prevX = lastWindowOriginX,
           (now - lastSampleTime) <= Self.recentSampleWindow,
           abs(winRect.minX - prevX) > Self.slideDeltaThreshold {
            lastWindowOriginX = winRect.minX
            lastSampleTime = now
            settledAt = now + Self.slideCooldown
            return false
        }

        lastWindowOriginX = winRect.minX
        lastSampleTime = now
        return now >= settledAt
    }

    mutating func reset() {
        lastWindowOriginX = nil
        lastSampleTime = 0
        settledAt = 0
    }
}

@MainActor
final class PurahActiveHoverNSView: NSView, PurahActiveHoverTrackable {
    var onHover: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?
    private(set) var isPointerInside = false
    private var slideGate = PurahBezelSlideHoverGate()

    private var clippedVisibleBounds: NSRect {
        bounds.intersection(visibleRect)
    }

    private func isHorizontallySettledInWindow(_ win: NSWindow) -> Bool {
        slideGate.isSettled(for: self, in: win)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.clipsToBounds = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }

        let inside: Bool = {
            let rect = clippedVisibleBounds
            guard let win = window, win.isVisible, !win.ignoresMouseEvents, !rect.isEmpty else {
                return false
            }
            guard isHorizontallySettledInWindow(win) else {
                return false
            }
            let localPoint = convert(win.mouseLocationOutsideOfEventStream, from: nil)
            return rect.contains(localPoint)
        }()

        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        if inside {
            opts.insert(.assumeInside)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: opts,
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.trackingArea = area

        if inside && !isPointerInside {
            isPointerInside = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isPointerInside else { return }
                self.onHover?(true)
            }
        } else if !inside && isPointerInside {
            isPointerInside = false
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isPointerInside else { return }
                self.onHover?(false)
            }
        }
    }

    func resetHoverState() {
        slideGate.reset()
        if isPointerInside {
            isPointerInside = false
            onHover?(false)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard let win = window, !win.ignoresMouseEvents, isHorizontallySettledInWindow(win) else { return }
        let rect = clippedVisibleBounds
        let localPoint = convert(event.locationInWindow, from: nil)
        guard !rect.isEmpty, rect.contains(localPoint) else { return }
        guard !isPointerInside else { return }
        isPointerInside = true
        onHover?(true)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let win = window, !win.ignoresMouseEvents, isHorizontallySettledInWindow(win) else {
            if isPointerInside {
                isPointerInside = false
                onHover?(false)
            }
            return
        }
        let rect = clippedVisibleBounds
        let localPoint = convert(event.locationInWindow, from: nil)
        let isInside = !rect.isEmpty && rect.contains(localPoint)
        if isInside {
            if !isPointerInside {
                isPointerInside = true
                onHover?(true)
            }
        } else if isPointerInside {
            isPointerInside = false
            onHover?(false)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if isPointerInside {
            isPointerInside = false
            onHover?(false)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            slideGate.reset()
            if isPointerInside {
                isPointerInside = false
                let callback = onHover
                DispatchQueue.main.async {
                    callback?(false)
                }
            }
        }
    }

    func dismantle() {
        let wasInside = isPointerInside
        let callback = onHover
        slideGate.reset()
        isPointerInside = false
        onHover = nil
        if wasInside {
            DispatchQueue.main.async {
                callback?(false)
            }
        }
    }
}
