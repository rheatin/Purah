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
                .lineLimit(4)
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
    }

    private var measuredTextWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let singleLine = (text as NSString).size(withAttributes: [.font: font]).width
        return min(ceil(singleLine) + 2, 356)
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

    private init() {}

    public func showWarning(
        message: String,
        icon: String? = nil,
        playsSound: Bool = true,
        durationSeconds: Double = 2.8
    ) {
        if playsSound {
            store?.triggerToastSound()
        }
        self.currentText = message

        fadeTask?.cancel()
        fadeTask = nil

        let panel = getOrCreatePanel()
        let hudView = TransientHUDCapsuleView(text: message, icon: icon)
        let hostingView = NSHostingView(rootView: hudView)
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.wantsLayer = true
        panel.contentView = hostingView

        positionPanel(panel, hostingView: hostingView, minWidth: 180)

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        fadeTask = Task { @MainActor [weak panel] in
            try? await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
            guard !Task.isCancelled, let panel else { return }

            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                panel.animator().alphaValue = 0.0
            }

            guard !Task.isCancelled else { return }
            if panel.alphaValue == 0.0 {
                panel.orderOut(nil)
            }
        }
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
        let hudView = TransientHUDCapsuleView(text: message)
        let hostingView = NSHostingView(rootView: hudView)
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.wantsLayer = true
        panel.contentView = hostingView

        positionPanel(panel, hostingView: hostingView, minWidth: 180)

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        fadeTask = Task { @MainActor [weak self, weak panel] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let panel else { return }

            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                panel.animator().alphaValue = 0.0
            }

            guard !Task.isCancelled else { return }
            if panel.alphaValue == 0.0 {
                panel.orderOut(nil)
            }
            if self?.panel === panel {
                // Done fading
            }
        }
    }

    private func positionPanel(_ panel: NSPanel, hostingView: NSView, minWidth: CGFloat = 180) {
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let rawW = fittingSize.width.isFinite ? fittingSize.width : minWidth
        let rawH = fittingSize.height.isFinite ? fittingSize.height : 40
        let width = min(max(ceil(rawW), minWidth), 460)
        let height = min(max(ceil(rawH), 36), 220)

        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.cornerRadius = min(20, height * 0.5)
        hostingView.layer?.cornerCurve = .continuous
        hostingView.layer?.masksToBounds = true

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        if let screen {
            let x = round(screen.frame.midX - width * 0.5)
            let y = round(screen.visibleFrame.minY + 90.0)
            panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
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
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false

        self.panel = p
        return p
    }
}
