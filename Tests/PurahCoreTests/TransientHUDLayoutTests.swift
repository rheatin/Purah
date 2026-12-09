// Tests/PurahCoreTests/TransientHUDLayoutTests.swift
import AppKit
import SwiftUI
import Testing
@testable import PurahApp

@Suite("Transient HUD Layout")
@MainActor
struct TransientHUDLayoutTests {
    @Test("Long toast messages wrap inside the capsule instead of being clipped")
    func longToastWraps() {
        let message = """
        The operation can’t be completed because the item “Archive” is in use by another application. \
        Close the application and try again, or choose a different destination for the copy.
        """
        let view = TransientHUDCapsuleView(text: message, icon: "exclamationmark.triangle.fill")
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.layoutSubtreeIfNeeded()

        let size = hosting.fittingSize
        #expect(size.width <= 460, "A toast must not grow past the panel's width cap")
        #expect(size.height > 48, "A multi-line message must wrap instead of staying one clipped line")
        #expect(size.height <= 220, "A toast must stay inside the panel's height cap")
    }

    @Test("Hovering a toast pauses auto-dismiss while keeping the panel click-through")
    func hoverPausesToastDismissalAndPreservesClickThrough() async throws {
        @MainActor
        final class HoverState {
            var isHovering = true
        }

        let controller = TransientHUDController()
        controller.hoverPollIntervalSeconds = 0.02
        controller.hoverExitGraceSeconds = 0.06
        let state = HoverState()
        controller.hoverProbe = { _ in state.isHovering }

        controller.showWarning(
            message: "The last update could not be installed: certificate mismatch.",
            icon: "exclamationmark.triangle.fill",
            playsSound: false,
            durationSeconds: 0.08
        )

        let panel = try #require(controller.panel)
        #expect(panel.ignoresMouseEvents == true, "Hover-pause must not break click-through")

        // Stay hovered past the normal duration; the toast must remain visible.
        try await Task.sleep(nanoseconds: 220_000_000)
        #expect(panel.alphaValue == 1.0, "Toast must not fade out while hovered")

        // Leaving hover resumes dismissal after the short grace window + fade.
        // Poll until the fade finishes instead of asserting after a fixed sleep,
        // because shared CI runners can stretch CoreAnimation / timer scheduling.
        state.isHovering = false
        let deadline = Date().addingTimeInterval(2.5)
        while panel.alphaValue > 0.0 && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(panel.alphaValue == 0.0, "Toast must dismiss once the cursor leaves")

        controller.dismissImmediate()
    }

    @Test("Capture the wrapped toast for visual review")
    func captureWrappedToast() throws {
        guard ProcessInfo.processInfo.environment["PURAH_CAPTURE_TOAST"] == "1" else { return }
        let message = """
        The operation can’t be completed because the item “Archive” is in use by another application. \
        Close the application and try again, or choose a different destination for the copy.
        """
        let hosting = NSHostingView(
            rootView: TransientHUDCapsuleView(text: message, icon: "exclamationmark.triangle.fill")
        )
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.layoutSubtreeIfNeeded()

        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))

        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/theme-visual-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png.write(to: dir.appendingPathComponent("toast-long-error.png"), options: .atomic)
    }
}
