// Sources/PurahUI/Common/PurahAutoFocus.swift
import SwiftUI
import AppKit

/// Zero-hit-test AppKit anchor placed behind a SwiftUI search well to
/// deterministically focus its embedded `NSTextField` inside non-activating
/// panels (`AmbientRailWindow`), `_NSPopoverWindow` (`.popover`), and standard
/// `NSWindow`s (Preferences).
///
/// SwiftUI's `@FocusState` alone often fails to promote a `.nonactivatingPanel`
/// or a freshly-opened `.popover` to key window status when Purah is an
/// `LSUIElement` accessory app. This anchor never intercepts pointer events
/// (`hitTest(_:) -> nil`) and only activates the app / key window on an
/// explicit user click or keyboard shortcut — never on hover.
@MainActor
public final class PurahAutoFocusAnchorNSView: NSView {
    /// Tracks the last trigger value applied by `PurahAutoFocusRepresentable`
    /// so repeated SwiftUI body evaluations with the same trigger do not
    /// re-steal focus.
    public var lastTrigger: Int = 0

    private var pendingFocus: Bool = false
    private var pendingSelectAll: Bool = false
    private var focusGeneration: UInt64 = 0
    private var scheduledWorkItem: DispatchWorkItem?
    private var retryWorkItem: DispatchWorkItem?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Zero-Block Click-Through invariant: this anchor is strictly invisible to
    /// hit-testing so it never blocks clicks, drags, or pass-through regions.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelScheduledWork()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && pendingFocus {
            pendingFocus = false
            focusEmbeddedTextField(selectAll: pendingSelectAll)
        }
    }

    /// Cancels any queued async focus attempt or 50ms retry.
    public func cancelPendingFocus() {
        pendingFocus = false
        cancelScheduledWork()
    }

    private func cancelScheduledWork() {
        focusGeneration &+= 1
        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
        retryWorkItem?.cancel()
        retryWorkItem = nil
    }

    /// Requests focus for the nearest editable `NSTextField` in the search
    /// container. If this anchor is not yet attached to a window, remembers
    /// the request and executes it inside `viewDidMoveToWindow()`.
    public func requestFocus(selectAll: Bool) {
        pendingSelectAll = selectAll
        guard window != nil else {
            pendingFocus = true
            return
        }
        pendingFocus = false
        focusEmbeddedTextField(selectAll: selectAll)
    }

    /// Schedules focusing the embedded `NSTextField` on the next main-queue
    /// turn, with a single cancellable 50ms retry in case SwiftUI is still
    /// mounting the platform text field (e.g. inside an animating `.popover`).
    public func focusEmbeddedTextField(selectAll: Bool) {
        cancelScheduledWork()
        let token = focusGeneration

        let primary = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.focusGeneration == token, let window = self.window else { return }
                self.scheduledWorkItem = nil
                if let textField = Self.findEditableTextField(near: self) {
                    Self.applyFocus(to: textField, in: window, selectAll: selectAll)
                    return
                }

                let retry = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.focusGeneration == token, let window = self.window else { return }
                        self.retryWorkItem = nil
                        if let textField = Self.findEditableTextField(near: self) {
                            Self.applyFocus(to: textField, in: window, selectAll: selectAll)
                        }
                    }
                }
                self.retryWorkItem = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: retry)
            }
        }
        scheduledWorkItem = primary
        DispatchQueue.main.async(execute: primary)
    }

    /// Walks upward from `anchor` up to 2 superviews (with a geometry-matched
    /// fallback up to 4 superviews for deeply nested SwiftUI hosting layers)
    /// and returns the visible, editable `NSTextField` belonging to the search
    /// well.
    public static func findEditableTextField(near anchor: NSView) -> NSTextField? {
        var current = anchor.superview
        var depth = 0
        while let container = current, depth < 4 {
            let candidates = collectEditableTextFields(in: container)
            if !candidates.isEmpty {
                if let matched = matchCandidate(candidates, for: anchor, in: container) {
                    return matched
                }
                if depth < 2 {
                    return candidates[0]
                }
            }
            current = container.superview
            depth += 1
        }
        return nil
    }

    /// Makes the window key (without changing floating z-order on
    /// `.nonactivatingPanel` windows) and promotes `textField` to first
    /// responder.
    public static func applyFocus(to textField: NSTextField, in window: NSWindow, selectAll: Bool) {
        NSApp?.activate(ignoringOtherApps: true)

        if !window.isKeyWindow {
            if window is NSPanel && window.styleMask.contains(.nonactivatingPanel) {
                window.makeKey()
            } else {
                window.makeKeyAndOrderFront(nil)
            }
        }

        let alreadyEditing = textField.currentEditor() != nil && window.firstResponder === textField.currentEditor()
        if !alreadyEditing {
            window.makeFirstResponder(textField)
        }

        if selectAll && !alreadyEditing && !textField.stringValue.isEmpty {
            textField.currentEditor()?.selectAll(nil)
        }
    }

    private static func collectEditableTextFields(in root: NSView) -> [NSTextField] {
        var result: [NSTextField] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if let textField = view as? NSTextField,
               textField.isEditable,
               textField.isEnabled,
               !textField.isHiddenOrHasHiddenAncestor {
                result.append(textField)
                return
            }
            for subview in view.subviews {
                visit(subview)
            }
        }
        visit(root)
        return result
    }

    private static func matchCandidate(
        _ candidates: [NSTextField],
        for anchor: NSView,
        in container: NSView
    ) -> NSTextField? {
        guard !anchor.bounds.isEmpty else {
            return candidates.count == 1 ? candidates[0] : nil
        }
        let anchorRect = anchor.convert(anchor.bounds, to: container).insetBy(dx: -2, dy: -2)
        if let centered = candidates.first(where: { candidate in
            let rect = candidate.convert(candidate.bounds, to: container)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            return anchorRect.contains(center)
        }) {
            return centered
        }
        return candidates.first(where: { candidate in
            let rect = candidate.convert(candidate.bounds, to: container)
            return anchorRect.intersects(rect)
        })
    }
}

private struct PurahAutoFocusRepresentable: NSViewRepresentable {
    let trigger: Int
    let selectAll: Bool

    func makeNSView(context: Context) -> PurahAutoFocusAnchorNSView {
        PurahAutoFocusAnchorNSView(frame: .zero)
    }

    func updateNSView(_ nsView: PurahAutoFocusAnchorNSView, context: Context) {
        if trigger != nsView.lastTrigger {
            nsView.lastTrigger = trigger
            if trigger != 0 {
                nsView.requestFocus(selectAll: selectAll)
            }
        }
    }

    static func dismantleNSView(_ nsView: PurahAutoFocusAnchorNSView, coordinator: ()) {
        nsView.cancelPendingFocus()
    }
}

public extension View {
    /// Reliably focuses the editable `TextField` inside this container whenever
    /// `trigger` changes to a non-zero value (including on initial mount if
    /// `trigger != 0`).
    func purahAutoFocusTextField(trigger: Int, selectAll: Bool = false) -> some View {
        background(
            PurahAutoFocusRepresentable(trigger: trigger, selectAll: selectAll)
                .allowsHitTesting(false)
        )
    }

    /// Convenience overload that focuses the embedded `TextField` whenever
    /// `trigger` transitions to `true`.
    func purahAutoFocusTextField(trigger: Bool, selectAll: Bool = false) -> some View {
        purahAutoFocusTextField(trigger: trigger ? 1 : 0, selectAll: selectAll)
    }
}
