// Sources/PurahApp/WindowControllers/TransientHUDController.swift
import AppKit
import SwiftUI
import PurahCore
import PurahUI

public struct TransientHUDCapsuleView: View {
    public let text: String
    public let icon: String?

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(text: String, icon: String? = nil) {
        self.text = text
        self.icon = icon
    }

    public var body: some View {
        let capsuleShape = UnevenRoundedRectangle(
            topLeadingRadius: 20,
            bottomLeadingRadius: 20,
            bottomTrailingRadius: 20,
            topTrailingRadius: 20,
            style: .continuous
        )

        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme))
            }
            Text(text)
                .font(tokens.displayFont(size: 13.5, weight: .semibold))
                .foregroundColor(tokens.hudPrimaryInk)
                .multilineTextAlignment(.leading)
                .lineLimit(8)
                // A maxWidth frame only caps the reported width; it does not
                // constrain the text's ideal one-line proposal during
                // `fittingSize`. Give the text a definite width so long
                // messages actually wrap and report their real height.
                .frame(width: measuredTextWidth, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .liquidDrawerBackground(shape: capsuleShape, accentColor: tokens.primaryAccent, includesOuterShadow: false)
        // Finder errors are long. Let the capsule grow in height and wrap
        // instead of forcing one line that the panel then clips.
        .frame(maxWidth: 420)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }

    private var measuredTextWidth: CGFloat {
        let baseFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let nsDesign: NSFontDescriptor.SystemDesign = switch tokens.fontDesign {
        case .monospaced: .monospaced
        case .rounded: .rounded
        case .serif: .serif
        default: .default
        }
        let font: NSFont = baseFont.fontDescriptor
            .withDesign(nsDesign)
            .flatMap { NSFont(descriptor: $0, size: 13.5) } ?? baseFont
        let singleLine = (text as NSString).size(withAttributes: [.font: font]).width
        let maxTextWidth: CGFloat = icon != nil ? 334 : 356
        return min(ceil(singleLine) + 4, maxTextWidth)
    }
}

@MainActor
public final class TransientHUDController {
    public static let shared = TransientHUDController()

    public weak var store: PurahWorkspaceStore?
    public private(set) var panel: NSPanel?
    public private(set) var isFrozen: Bool = false
    public private(set) var currentText: String = ""
    private var fadeTask: Task<Void, Never>?
    nonisolated(unsafe) private var fullScreenObserver: (any NSObjectProtocol)?

    /// Pointer-hover probe used to keep a visible toast open while hovered.
    /// Checking `NSEvent.mouseLocation` against `panel.frame` preserves
    /// `panel.ignoresMouseEvents = true` (zero click-through regression and no
    /// Accessibility permission required). Overridable in tests.
    var hoverProbe: @MainActor (NSPanel) -> Bool = { panel in
        NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)
    }

    /// Brief grace window after the cursor leaves a hovered toast so it does
    /// not vanish on the very frame the pointer exits.
    var hoverExitGraceSeconds: Double = 0.8

    /// Poll cadence while a toast is on screen. Stops as soon as it dismisses.
    var hoverPollIntervalSeconds: Double = 0.08

    internal init() {
        fullScreenObserver = NotificationCenter.default.addObserver(
            forName: PurahWorkspaceStore.showInFullScreenSpacesDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let changedStore = note.object as? PurahWorkspaceStore
            MainActor.assumeIsolated {
                guard let self else { return }
                if let boundStore = self.store, let changedStore, changedStore !== boundStore {
                    return
                }
                let show = (self.store ?? changedStore)?.showInFullScreenSpaces ?? true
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
        let enabled = showInFullScreenSpaces ?? store?.showInFullScreenSpaces ?? true
        panel?.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(showInFullScreenSpaces: enabled)
    }

    public func showWarning(
        message: String,
        icon: String? = nil,
        playsSound: Bool = true,
        durationSeconds: Double = 2.8,
        pausesOnHover: Bool = true
    ) {
        if playsSound {
            store?.triggerToastSound()
        }
        self.currentText = message

        fadeTask?.cancel()
        fadeTask = nil

        let panel = getOrCreatePanel()
        panel.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(
            showInFullScreenSpaces: store?.showInFullScreenSpaces ?? true
        )
        let hudView = TransientHUDCapsuleView(text: message, icon: icon)
        let hostingView = NSHostingView(rootView: hudView)
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.wantsLayer = true
        panel.contentView = hostingView

        positionPanel(panel, hostingView: hostingView, minWidth: 180)
        presentPanel(panel)

        scheduleDismiss(
            for: panel,
            durationSeconds: durationSeconds,
            fadeDuration: 0.25,
            pausesOnHover: pausesOnHover
        )
    }

    public func show(isFrozen: Bool) {
        show(isFrozen: isFrozen, shortcut: "⌥⇥")
    }

    public func show(isFrozen: Bool, shortcut: String) {
        store?.triggerControlHaptic(.levelChange)
        self.isFrozen = isFrozen
        let message = isFrozen
            ? String(format: "hud.railsFrozen".localized, shortcut)
            : "hud.railsActive".localized
        self.currentText = message

        fadeTask?.cancel()
        fadeTask = nil

        let panel = getOrCreatePanel()
        panel.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(
            showInFullScreenSpaces: store?.showInFullScreenSpaces ?? true
        )
        let hudView = TransientHUDCapsuleView(
            text: message,
            icon: isFrozen ? "snowflake" : "sparkles"
        )
        let hostingView = NSHostingView(rootView: hudView)
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.wantsLayer = true
        panel.contentView = hostingView

        positionPanel(panel, hostingView: hostingView, minWidth: 180)
        presentPanel(panel)

        scheduleDismiss(
            for: panel,
            durationSeconds: 0.8,
            fadeDuration: 0.20,
            pausesOnHover: true
        )
    }

    /// Presents the HUD capsule cleanly, cancelling any in-flight AppKit fade-out
    /// animation so rapid back-to-back toasts never dip or flicker.
    private func presentPanel(_ panel: NSPanel) {
        let wasVisible = panel.isVisible && panel.alphaValue > 0.05
        let shouldAnimateIn = !wasVisible
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && !EdgeMouseMonitor.isTestingEnvironment

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = shouldAnimateIn ? 0.0 : 1.0
        }
        panel.alphaValue = shouldAnimateIn ? 0.0 : 1.0
        panel.orderFrontRegardless()

        if shouldAnimateIn {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        }
    }

    private func scheduleDismiss(
        for panel: NSPanel,
        durationSeconds: Double,
        fadeDuration: Double,
        pausesOnHover: Bool
    ) {
        fadeTask?.cancel()
        // Captured, not read through `self`, so the task holds no reference to
        // the controller: a toast hovered indefinitely must not keep it alive.
        let probe = pausesOnHover ? hoverProbe : nil
        let pollSeconds = max(0.01, hoverPollIntervalSeconds)
        let exitGrace = max(0, hoverExitGraceSeconds)

        fadeTask = Task { @MainActor [weak panel] in
            guard let panel else { return }
            var remaining = max(0, durationSeconds)
            var wasHovered = false

            while !Task.isCancelled {
                // Run the clock down, holding it still whenever the pointer is
                // over the toast. Polling in small steps (rather than sleeping
                // the whole duration) is what makes hover discoverable at all.
                while remaining > 0, !Task.isCancelled {
                    if let probe, probe(panel) {
                        wasHovered = true
                        if panel.alphaValue < 1.0 {
                            panel.alphaValue = 1.0
                        }
                        try? await Task.sleep(nanoseconds: UInt64(pollSeconds * 1_000_000_000))
                        continue
                    }

                    // The cursor just left: give it a grace window, so a toast
                    // is not dismissed in the same frame the pointer exits.
                    if wasHovered {
                        wasHovered = false
                        remaining = max(remaining, exitGrace)
                    }

                    let step = probe == nil ? remaining : min(remaining, pollSeconds)
                    try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                    remaining -= step
                }

                guard !Task.isCancelled else { return }

                if let probe, probe(panel) {
                    wasHovered = true
                    continue
                }

                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = fadeDuration
                    panel.animator().alphaValue = 0.0
                }

                // A newer toast cancelled this one mid-fade and owns the panel
                // now. Restoring alpha keeps its fade from being stolen; the
                // newer task schedules its own dismissal.
                guard !Task.isCancelled else {
                    panel.alphaValue = 1.0
                    return
                }

                // The cursor landed on the toast while it was fading out.
                // Bring it back rather than dismissing what was being read.
                if let probe, probe(panel) {
                    panel.alphaValue = 1.0
                    wasHovered = true
                    remaining = exitGrace
                    continue
                }

                if panel.alphaValue <= 0.01 {
                    panel.orderOut(nil)
                }
                return
            }
        }
    }

    /// Computes the centered, safely clamped HUD panel frame inside `visibleFrame`
    /// so left/right macOS Docks and short displays never clip or off-center toasts.
    internal static func resolvedPanelFrame(
        contentSize: CGSize,
        visibleFrame: NSRect,
        minWidth: CGFloat = 180
    ) -> NSRect {
        let inset: CGFloat = 12
        let maxAvailW = max(visibleFrame.width - inset * 2, minWidth)
        let maxAvailH = max(visibleFrame.height - inset * 2, 36)
        let rawW = contentSize.width.isFinite ? contentSize.width : minWidth
        let rawH = contentSize.height.isFinite ? contentSize.height : 40
        let width = min(max(ceil(rawW), minWidth), min(460, maxAvailW))
        let height = min(max(ceil(rawH), 36), min(220, maxAvailH))

        let idealX = round(visibleFrame.midX - width * 0.5)
        let idealY = round(visibleFrame.minY + 90.0)
        let clampedX = min(max(idealX, visibleFrame.minX + inset), visibleFrame.maxX - width - inset)
        let clampedY = min(max(idealY, visibleFrame.minY + inset), visibleFrame.maxY - height - inset)
        return NSRect(x: clampedX, y: clampedY, width: width, height: height)
    }

    private func positionPanel(_ panel: NSPanel, hostingView: NSView, minWidth: CGFloat = 180) {
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let targetFrame: NSRect
        if let screen {
            targetFrame = Self.resolvedPanelFrame(
                contentSize: fittingSize,
                visibleFrame: screen.visibleFrame,
                minWidth: minWidth
            )
        } else {
            let rawW = fittingSize.width.isFinite ? fittingSize.width : minWidth
            let rawH = fittingSize.height.isFinite ? fittingSize.height : 40
            targetFrame = NSRect(
                x: 0,
                y: 0,
                width: min(max(ceil(rawW), minWidth), 460),
                height: min(max(ceil(rawH), 36), 220)
            )
        }

        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.cornerRadius = min(20, targetFrame.height * 0.5)
        hostingView.layer?.cornerCurve = .continuous
        hostingView.layer?.masksToBounds = true

        if screen != nil {
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
        }
    }

    public func dismissImmediate() {
        fadeTask?.cancel()
        fadeTask = nil
        panel?.alphaValue = 0.0
        panel?.orderOut(nil)
    }

    private func getOrCreatePanel() -> NSPanel {
        if let existing = self.panel {
            return existing
        }

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 60),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(
            showInFullScreenSpaces: store?.showInFullScreenSpaces ?? true
        )
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false

        self.panel = p
        return p
    }
}
