// Tests/PurahCoreTests/HoverPreviewControllerTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI
@testable import PurahApp

/// Serializes cross-suite access to `ClipboardHoverPreviewController.shared` when Swift Testing
/// runs `HoverPreviewControllerTests` concurrently with `ClipboardPluginTests`.
@MainActor
enum HoverPreviewControllerTestGate {
    private static var isLocked = false
    private static var waiters: [CheckedContinuation<Void, Never>] = []

    static func withLock<T>(_ operation: @MainActor () async throws -> T) async rethrows -> T {
        if isLocked {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        } else {
            isLocked = true
        }
        defer {
            if waiters.isEmpty {
                isLocked = false
            } else {
                let next = waiters.removeFirst()
                next.resume()
            }
        }
        return try await operation()
    }
}

@Suite("Hover Preview Controller & Aperture Sizing Tests", .serialized)
@MainActor
struct HoverPreviewControllerTests {

    private static let allThemeIds: [String] = [
        "liquid-native",
        "obsidian-mono",
        "sheikah-slate",
        "daylight-paper",
        "tactile-studio"
    ]

    private func makeTestImageFile(in dir: URL, size: NSSize = NSSize(width: 120, height: 80)) throws -> URL {
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.systemTeal.drawSwatch(in: NSRect(origin: .zero, size: size))
        img.unlockFocus()
        guard let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "HoverPreviewControllerTests", code: 1)
        }
        let url = dir.appendingPathComponent("sample_\(Int(size.width))x\(Int(size.height)).png")
        try png.write(to: url)
        return url
    }

    private func makeTestShelfFile(in dir: URL, name: String = "notes.txt", ext: String = "txt", content: Data = Data("Hello Purah Shelf File\nLine 2\nLine 3".utf8)) throws -> (ShelfFileItem, URL) {
        let url = dir.appendingPathComponent(name)
        try content.write(to: url)
        let item = ShelfFileItem(
            name: name,
            sizeDescription: "\(content.count) B",
            fileExtension: ext,
            filePath: url.path
        )
        return (item, url)
    }

    @Test("PurahActiveBlurBackdropView returns bounded sizeThatFits under unspecified proposal")
    func testBackdropSizeThatFitsBounded() {
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let hosting = NSHostingView(rootView: PurahActiveBlurBackdropView(colorScheme: scheme))
            hosting.sizingOptions = [.intrinsicContentSize]
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            #expect(size.width.isFinite && size.height.isFinite)
            #expect(size.width >= 0 && size.width <= 1)
            #expect(size.height >= 0 && size.height <= 1)
        }
    }

    @Test("Aperture NSHostingView fittingSize and NSPanel placement across all 5 themes and 4 preview types")
    func testApertureSizingAcrossThemesAndTypes() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_hover_preview_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let imageURL = try makeTestImageFile(in: tmpDir)
        let (shelfFile, shelfURL) = try makeTestShelfFile(in: tmpDir)

        let textItem = ClipboardItem(
            id: "text-1",
            type: .text(String(repeating: "Line of text for hover preview inspection.\n", count: 12))
        )
        let hugeTextItem = ClipboardItem(
            id: "text-huge",
            type: .text(String(repeating: "Long paragraph line without breaks — testing scroll & sizing bounds! ", count: 120))
        )
        let imageItem = ClipboardItem(
            id: "image-1",
            type: .image(filePath: imageURL.path, thumbnailPath: "", pixelWidth: 120, pixelHeight: 80, byteSize: 4096)
        )
        let colorItem = ClipboardItem(
            id: "color-1",
            type: .color(hex: "#00E5A3", red: 0.0, green: 0.898, blue: 0.639, alpha: 1.0)
        )

        let originalThemeId = ThemeManager.shared.activeThemePackId
        defer {
            ThemeManager.shared.selectThemePack(id: originalThemeId)
        }

        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        for scheme in [ColorScheme.dark, ColorScheme.light] {
            for themeId in Self.allThemeIds {
                ThemeManager.shared.selectThemePack(id: themeId)
                let palette = ThemeManager.shared.palette

                let cases: [(String, ClipboardHoverApertureView)] = [
                    ("text", ClipboardHoverApertureView(item: textItem, palette: palette, isPinned: true)),
                    ("hugeText", ClipboardHoverApertureView(item: hugeTextItem, palette: palette, isPinned: true)),
                    ("image", ClipboardHoverApertureView(item: imageItem, palette: palette, isPinned: true)),
                    ("color", ClipboardHoverApertureView(item: colorItem, palette: palette, isPinned: true)),
                    ("shelfFile", ClipboardHoverApertureView(shelfFile: shelfFile, url: shelfURL, item: nil, palette: palette, isPinned: true))
                ]

                for (kind, rawView) in cases {
                    let panel = NSPanel(
                        contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
                        styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                        backing: .buffered,
                        defer: false
                    )
                    panel.level = NSWindow.Level(NSWindow.Level.floating.rawValue + 1)
                    panel.isOpaque = false
                    panel.backgroundColor = .clear
                    panel.hasShadow = true
                    panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)

                    let hostingView = NSHostingView(rootView: rawView.environment(\.colorScheme, scheme))
                    hostingView.sizingOptions = [.intrinsicContentSize]
                    hostingView.wantsLayer = true
                    hostingView.appearance = panel.appearance
                    panel.contentView = hostingView
                    hostingView.layoutSubtreeIfNeeded()

                    let cornerRadius = CGFloat(ThemeManager.shared.activeThemePack.geometry.drawerOuterRadius)
                    hostingView.layer?.backgroundColor = NSColor.clear.cgColor
                    hostingView.layer?.cornerRadius = cornerRadius
                    hostingView.layer?.cornerCurve = .continuous
                    hostingView.layer?.masksToBounds = true

                    let fittingSize = hostingView.fittingSize
                    #expect(fittingSize.width.isFinite, "scheme=\(scheme) theme=\(themeId) kind=\(kind) width must be finite")
                    #expect(fittingSize.height.isFinite, "scheme=\(scheme) theme=\(themeId) kind=\(kind) height must be finite")
                    #expect(fittingSize.width >= 260 && fittingSize.width <= 400,
                            "scheme=\(scheme) theme=\(themeId) kind=\(kind) fittingSize.width=\(fittingSize.width) out of 260...400")
                    #expect(fittingSize.height >= 100 && fittingSize.height <= 460,
                            "scheme=\(scheme) theme=\(themeId) kind=\(kind) fittingSize.height=\(fittingSize.height) out of 100...460")
                    if kind == "hugeText" {
                        #expect(fittingSize.height >= 240,
                                "scheme=\(scheme) theme=\(themeId) kind=hugeText must not collapse ScrollView (got \(fittingSize.height))")
                    }

                    let width = min(max(ceil(fittingSize.width), 280), 400)
                    let height = min(max(ceil(fittingSize.height), 100), 460)
                    let drawerWidth: CGFloat = 360
                    let x = max(visibleRect.maxX - drawerWidth - width - 4.0, visibleRect.minX + 4.0)
                    let y = min(max(visibleRect.midY - (height / 2.0), visibleRect.minY + 10.0), visibleRect.maxY - height - 10.0)
                    let frame = NSRect(x: x, y: y, width: width, height: height)

                    panel.setFrame(frame, display: true)
                    panel.invalidateShadow()
                    panel.alphaValue = 1.0
                    panel.orderFrontRegardless()
                    defer {
                        panel.orderOut(nil)
                        panel.contentView = nil
                    }

                    #expect(panel.isVisible == true, "scheme=\(scheme) theme=\(themeId) kind=\(kind) panel should be visible")
                    #expect(visibleRect.contains(panel.frame),
                            "scheme=\(scheme) theme=\(themeId) kind=\(kind) panel.frame=\(panel.frame) must lie inside visibleRect=\(visibleRect)")

                    if let contentView = panel.contentView,
                       let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) {
                        contentView.cacheDisplay(in: contentView.bounds, to: rep)
                        let data = rep.bitmapData
                        let totalBytes = rep.bytesPerRow * rep.pixelsHigh
                        var hasVisiblePixel = false
                        if let data {
                            var offset = 3
                            while offset < totalBytes {
                                if data[offset] > 10 {
                                    hasVisiblePixel = true
                                    break
                                }
                                offset += 4
                            }
                        }
                        #expect(hasVisiblePixel, "scheme=\(scheme) theme=\(themeId) kind=\(kind) rendered zero non-transparent pixels")
                        let cornerAlpha = rep.colorAt(x: 1, y: 1)?.alphaComponent ?? -1
                        #expect(cornerAlpha == 0,
                                "scheme=\(scheme) theme=\(themeId) kind=\(kind) corner pixel (1,1) alpha=\(cornerAlpha) must be 0 (no dark box/shadow bleed)")
                    } else {
                        Issue.record("scheme=\(scheme) theme=\(themeId) kind=\(kind) failed to allocate bitmapImageRep")
                    }
                }
            }
        }
    }

    @Test("ClipboardHoverPreviewController togglePin places visible panel inside screen across themes and shelf files")
    func testControllerTogglePinVisibilityAndFrame() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            let tmpDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah_hover_ctrl_test_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let (binaryShelfFile, _) = try makeTestShelfFile(
                in: tmpDir,
                name: "archive.bin",
                ext: "bin",
                content: Data([0x00, 0x01, 0x02, 0xFF, 0xFE])
            )

            let defaults = TestDefaults.make(TestDefaults.uniqueName("hover_preview_ctrl"))
            let store = PurahWorkspaceStore(userDefaults: defaults)
            let originalThemeId = ThemeManager.shared.activeThemePackId
            defer {
                ClipboardHoverPreviewController.shared.forceHide()
                ThemeManager.shared.selectThemePack(id: originalThemeId)
            }

            let item = ClipboardItem(
                id: "ctrl-text-1",
                type: .text("QuickLook preview content\nSecond line\nThird line")
            )
            let shortItem = ClipboardItem(id: "ctrl-short-1", type: .text("hi"))
            let longSingleLineItem = ClipboardItem(
                id: "ctrl-long-1",
                type: .text(String(repeating: "abcdef0123456789 ", count: 40))
            )
            let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

            for (label, testItem) in [("multiLine", item), ("short", shortItem), ("longSingleLine", longSingleLineItem)] {
                for themeId in Self.allThemeIds {
                    ThemeManager.shared.selectThemePack(id: themeId)
                    ClipboardHoverPreviewController.shared.forceHide()
                    ClipboardHoverPreviewController.shared.togglePin(
                        item: testItem,
                        edge: .right,
                        palette: ThemeManager.shared.palette,
                        drawerWidth: 360,
                        store: store
                    )
                    try await Task.sleep(for: .milliseconds(250))
                    let insetFrame = store.activePreviewScreenFrame
                    #expect(insetFrame != nil)
                    if let insetFrame {
                        let panelFrame = insetFrame.insetBy(dx: 28.0, dy: 20.0)
                        #expect(panelFrame.width >= 260 && panelFrame.width <= 400,
                                "label=\(label) theme=\(themeId) panelFrame.width=\(panelFrame.width) out of range")
                        #expect(panelFrame.height >= 100 && panelFrame.height <= 460,
                                "label=\(label) theme=\(themeId) panelFrame.height=\(panelFrame.height) out of range")
                        #expect(visibleRect.contains(panelFrame),
                                "label=\(label) theme=\(themeId) panelFrame=\(panelFrame) outside visibleRect=\(visibleRect)")

                        if let actualPanel = NSApp.windows.compactMap({ $0 as? NSPanel }).first(where: {
                            $0.isVisible && $0.level == NSWindow.Level(NSWindow.Level.floating.rawValue + 1) && $0.frame == panelFrame
                        }) {
                            let cvBounds = actualPanel.contentView?.bounds ?? .zero
                            var hasPixel = false
                            var cornerAlpha: CGFloat = -1
                            if let cv = actualPanel.contentView,
                               cvBounds.width > 0, cvBounds.height > 0,
                               let rep = cv.bitmapImageRepForCachingDisplay(in: cvBounds) {
                                cv.cacheDisplay(in: cvBounds, to: rep)
                                if let data = rep.bitmapData {
                                    let total = rep.bytesPerRow * rep.pixelsHigh
                                    var offset = 3
                                    while offset < total {
                                        if data[offset] > 10 {
                                            hasPixel = true
                                            break
                                        }
                                        offset += 4
                                    }
                                }
                                cornerAlpha = rep.colorAt(x: 1, y: 1)?.alphaComponent ?? -1
                            }
                            #expect(actualPanel.hasShadow == true, "label=\(label) theme=\(themeId) must enable WindowServer shadow")
                            #expect(actualPanel.alphaValue > 0.9, "label=\(label) theme=\(themeId) alphaValue=\(actualPanel.alphaValue)")
                            #expect(hasPixel, "label=\(label) theme=\(themeId) actualPanel rendered zero visible pixels")
                            #expect(cornerAlpha == 0, "label=\(label) theme=\(themeId) corner pixel (1,1) alpha=\(cornerAlpha) must be 0")
                        } else {
                            Issue.record("label=\(label) theme=\(themeId) could not find visible NSPanel at \(panelFrame)")
                        }
                    }
                }
            }

            // Also test Drop Shelf binary file pin path
            ThemeManager.shared.selectThemePack(id: "tactile-studio")
            ClipboardHoverPreviewController.shared.forceHide()
            ClipboardHoverPreviewController.shared.togglePin(
                shelfFile: binaryShelfFile,
                edge: .left,
                palette: ThemeManager.shared.palette,
                drawerWidth: 360,
                store: store
            )
            try await Task.sleep(for: .milliseconds(250))
            let shelfInsetFrame = store.activePreviewScreenFrame
            #expect(shelfInsetFrame != nil)
            if let shelfInsetFrame {
                let panelFrame = shelfInsetFrame.insetBy(dx: 28.0, dy: 20.0)
                #expect(panelFrame.width >= 260 && panelFrame.width <= 400)
                #expect(panelFrame.height >= 100 && panelFrame.height <= 460)
                #expect(visibleRect.contains(panelFrame))
            }
        }
    }

    @Test("ClipboardHoverPreviewController show() displays visible panel after dwell and resists stale hide completion")
    func testControllerShowAfterDwellAndRapidRetrigger() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            let originalThemeId = ThemeManager.shared.activeThemePackId
            defer {
                ClipboardHoverPreviewController.shared.forceHide()
                ThemeManager.shared.selectThemePack(id: originalThemeId)
            }
            ThemeManager.shared.selectThemePack(id: "liquid-native")
            ClipboardHoverPreviewController.shared.forceHide()

            let itemA = ClipboardItem(id: "hover-test-a", type: .text("Hover quicklook preview line 1\nLine 2"))
            let itemB = ClipboardItem(id: "hover-test-b", type: .text("Second hover quicklook preview\nAnother line"))

            ClipboardHoverPreviewController.shared.show(
                item: itemA,
                edge: .right,
                palette: ThemeManager.shared.palette,
                drawerWidth: 380,
                dwell: 0.04
            )
            try await Task.sleep(for: .milliseconds(300))

            // Trigger hide() and then immediately re-show itemB during the hide fade window
            ClipboardHoverPreviewController.shared.hide()
            try await Task.sleep(for: .milliseconds(160))
            ClipboardHoverPreviewController.shared.show(
                item: itemB,
                edge: .right,
                palette: ThemeManager.shared.palette,
                drawerWidth: 380,
                dwell: 0.04
            )
            try await Task.sleep(for: .milliseconds(350))

            let panels = NSApp.windows.compactMap { $0 as? NSPanel }.filter {
                $0.isVisible && $0.level == NSWindow.Level(NSWindow.Level.floating.rawValue + 1)
            }
            #expect(!panels.isEmpty, "Expected hover preview panel to stay visible after rapid hide->show")
            if let p = panels.first {
                // AppKit's NSPanel defaults to hidesOnDeactivate = true, which hides
                // non-activating panels and suppresses orderFrontRegardless() whenever
                // NSApp resigns active (e.g., after opening and closing Preferences)
                // while Purah runs as an LSUIElement background accessory app.
                #expect(p.hidesOnDeactivate == false, "ClipboardHoverPreviewController panel must set hidesOnDeactivate = false")
                #expect(p.alphaValue > 0.9, "Expected hover preview panel alphaValue > 0.9, got \(p.alphaValue)")
                #expect(p.frame.width >= 260 && p.frame.width <= 400)
                #expect(p.frame.height >= 100 && p.frame.height <= 460)
            }
        }
    }

    @Test("TransientHUDCapsuleView fittingSize and panel sizing across all 5 themes")
    func testTransientHUDSizingAcrossThemes() {
        let originalThemeId = ThemeManager.shared.activeThemePackId
        defer {
            TransientHUDController.shared.dismissImmediate()
            ThemeManager.shared.selectThemePack(id: originalThemeId)
        }

        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        for themeId in Self.allThemeIds {
            ThemeManager.shared.selectThemePack(id: themeId)
            let hudView = TransientHUDCapsuleView(text: "Copied to Clipboard", icon: "checkmark.circle.fill")
            let hosting = NSHostingView(rootView: hudView)
            hosting.sizingOptions = [.intrinsicContentSize]
            hosting.wantsLayer = true
            hosting.layoutSubtreeIfNeeded()
            let fitting = hosting.fittingSize
            #expect(fitting.width.isFinite && fitting.height.isFinite)
            #expect(fitting.width >= 120 && fitting.width <= 500,
                    "theme=\(themeId) HUD fitting.width=\(fitting.width) out of 120...500")
            #expect(fitting.height >= 32 && fitting.height <= 100,
                    "theme=\(themeId) HUD fitting.height=\(fitting.height) out of 32...100")

            TransientHUDController.shared.showWarning(
                message: "Copied to Clipboard",
                icon: "checkmark.circle.fill",
                playsSound: false,
                durationSeconds: 0.2
            )
            if let panel = TransientHUDController.shared.panel {
                #expect(panel.isVisible == true)
                #expect(panel.hasShadow == true, "theme=\(themeId) HUD panel must enable WindowServer shadow")
                #expect(panel.frame.width >= 120 && panel.frame.width <= 500,
                        "theme=\(themeId) HUD panel.frame.width=\(panel.frame.width)")
                #expect(panel.frame.height >= 32 && panel.frame.height <= 100,
                        "theme=\(themeId) HUD panel.frame.height=\(panel.frame.height)")
                #expect(visibleRect.contains(panel.frame),
                        "theme=\(themeId) HUD panel.frame=\(panel.frame) outside visibleRect=\(visibleRect)")
                if let cv = panel.contentView,
                   let rep = cv.bitmapImageRepForCachingDisplay(in: cv.bounds) {
                    cv.cacheDisplay(in: cv.bounds, to: rep)
                    let cornerAlpha = rep.colorAt(x: 1, y: 1)?.alphaComponent ?? -1
                    #expect(cornerAlpha == 0,
                            "theme=\(themeId) HUD corner pixel (1,1) alpha=\(cornerAlpha) must be 0")
                }
            } else {
                Issue.record("theme=\(themeId) TransientHUDController.panel is nil")
            }
        }
    }

    // MARK: - Hover Preview Delivery Regression Helpers

    private struct TrackingAreaSnapshot: CustomStringConvertible {
        let viewClass: String
        let ownerClass: String
        let ptrHex: String
        let rectInView: NSRect
        let rectInWindow: NSRect
        let options: NSTrackingArea.Options

        var optionNames: [String] {
            var names: [String] = []
            if options.contains(.mouseEnteredAndExited) { names.append("mouseEnteredAndExited") }
            if options.contains(.mouseMoved) { names.append("mouseMoved") }
            if options.contains(.cursorUpdate) { names.append("cursorUpdate") }
            if options.contains(.activeWhenFirstResponder) { names.append("activeWhenFirstResponder") }
            if options.contains(.activeInKeyWindow) { names.append("activeInKeyWindow") }
            if options.contains(.activeInActiveApp) { names.append("activeInActiveApp") }
            if options.contains(.activeAlways) { names.append("activeAlways") }
            if options.contains(.assumeInside) { names.append("assumeInside") }
            if options.contains(.inVisibleRect) { names.append("inVisibleRect") }
            if options.contains(.enabledDuringMouseDrag) { names.append("enabledDuringMouseDrag") }
            return names
        }

        var description: String {
            "view=\(viewClass) owner=\(ownerClass) ptr=\(ptrHex) winRect=\(rectInWindow) options=[\(optionNames.joined(separator: ", "))]"
        }
    }

    private func collectTrackingAreas(in root: NSView) -> [TrackingAreaSnapshot] {
        var result: [TrackingAreaSnapshot] = []
        func walk(_ view: NSView) {
            for area in view.trackingAreas {
                let effectiveRect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
                let winRect = view.convert(effectiveRect, to: nil)
                let ptr = UInt(bitPattern: Unmanaged.passUnretained(area).toOpaque())
                result.append(
                    TrackingAreaSnapshot(
                        viewClass: String(describing: type(of: view)),
                        ownerClass: area.owner.map { String(describing: type(of: $0)) } ?? "nil",
                        ptrHex: String(format: "0x%lx", ptr),
                        rectInView: effectiveRect,
                        rectInWindow: winRect,
                        options: area.options
                    )
                )
            }
            for sub in view.subviews {
                walk(sub)
            }
        }
        walk(root)
        return result
    }

    private func forceUpdateAllTrackingAreas(in root: NSView) {
        root.updateTrackingAreas()
        for sub in root.subviews {
            forceUpdateAllTrackingAreas(in: sub)
        }
    }

    private func collectSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for sub in root.subviews {
            result.append(contentsOf: collectSubviews(in: sub))
        }
        return result
    }

    private final class SyntheticCursorTestPanel: NSPanel {
        var syntheticMouseLocation: NSPoint = NSPoint(x: -100, y: -100)

        override var mouseLocationOutsideOfEventStream: NSPoint {
            syntheticMouseLocation
        }
    }

    private func makeInactiveNonActivatingPanel(frame: NSRect) -> NSPanel {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let panel = SyntheticCursorTestPanel(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return panel
    }

    private func findHoverPreviewPanel() -> NSPanel? {
        NSApp.windows
            .compactMap { $0 as? NSPanel }
            .first(where: { $0.level == NSWindow.Level(NSWindow.Level.floating.rawValue + 1) })
    }

    /// Simulates AppKit/WindowServer hover delivery to an inactive non-activating panel
    /// (`NSApp.isActive == false`, `panel.isKeyWindow == false`):
    /// - Only `.activeAlways` tracking areas are activated by WindowServer when the app is
    ///   inactive and the window is non-key (`.activeInActiveApp` and `.activeInKeyWindow`
    ///   are suppressed by AppKit).
    /// - When `respectOpaqueSubviewHitTest` is `true`, if `panel.contentView?.hitTest(windowPoint)`
    ///   lands on a custom AppKit leaf `NSView` (such as `DraggableShelfItemNSView`), tracking
    ///   events go to that view's tracking areas instead of SwiftUI's underlying hover recognizer.
    private func dispatchInactiveHover(
        at windowPoint: NSPoint,
        in panel: NSPanel,
        rootView: NSView,
        sendEnter: Bool = true,
        onlyTrackingAreas: Set<ObjectIdentifier>? = nil
    ) async throws {
        let now = ProcessInfo.processInfo.systemUptime
        (panel as? SyntheticCursorTestPanel)?.syntheticMouseLocation = windowPoint

        if sendEnter {
            func deliverActiveAlwaysEnters(_ view: NSView) {
                for area in view.trackingAreas {
                    if let filter = onlyTrackingAreas, !filter.contains(ObjectIdentifier(area)) {
                        continue
                    }
                    guard area.options.contains(.activeAlways),
                          area.options.contains(.mouseEnteredAndExited) else {
                        continue
                    }
                    let effectiveRect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
                    let winRect = view.convert(effectiveRect, to: nil)
                    guard winRect.contains(windowPoint) else { continue }
                    let areaPtr = Unmanaged.passUnretained(area).toOpaque()
                    if let enterEvent = NSEvent.enterExitEvent(
                        with: .mouseEntered,
                        location: windowPoint,
                        modifierFlags: [],
                        timestamp: now,
                        windowNumber: panel.windowNumber,
                        context: nil,
                        eventNumber: 1,
                        trackingNumber: Int(bitPattern: areaPtr),
                        userData: nil
                    ) {
                        if let ownerResponder = area.owner as? NSResponder {
                            ownerResponder.mouseEntered(with: enterEvent)
                        }
                    }
                }
                for sub in view.subviews {
                    deliverActiveAlwaysEnters(sub)
                }
            }
            deliverActiveAlwaysEnters(rootView)
        }

        for step in 0..<3 {
            let pt = NSPoint(x: windowPoint.x + CGFloat(step), y: windowPoint.y)
            (panel as? SyntheticCursorTestPanel)?.syntheticMouseLocation = pt
            if let moveEvent = NSEvent.mouseEvent(
                with: .mouseMoved,
                location: pt,
                modifierFlags: [],
                timestamp: now + Double(step) * 0.01,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 10 + step,
                clickCount: 0,
                pressure: 0
            ) {
                func deliverActiveAlwaysMoves(_ view: NSView) {
                    for area in view.trackingAreas {
                        if let filter = onlyTrackingAreas, !filter.contains(ObjectIdentifier(area)) {
                            continue
                        }
                        guard area.options.contains(.activeAlways),
                              area.options.contains(.mouseMoved) else {
                            continue
                        }
                        let effectiveRect = area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect
                        let winRect = view.convert(effectiveRect, to: nil)
                        guard winRect.contains(pt) else { continue }
                        if let ownerResponder = area.owner as? NSResponder {
                            ownerResponder.mouseMoved(with: moveEvent)
                        }
                    }
                    for sub in view.subviews {
                        deliverActiveAlwaysMoves(sub)
                    }
                }
                deliverActiveAlwaysMoves(rootView)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func dispatchInactiveExit(
        at windowPoint: NSPoint,
        in panel: NSPanel,
        rootView: NSView
    ) async throws {
        let now = ProcessInfo.processInfo.systemUptime
        (panel as? SyntheticCursorTestPanel)?.syntheticMouseLocation = windowPoint
        func deliverExits(_ view: NSView) {
            for area in view.trackingAreas {
                guard area.options.contains(.activeAlways),
                      area.options.contains(.mouseEnteredAndExited) else {
                    continue
                }
                let areaPtr = Unmanaged.passUnretained(area).toOpaque()
                if let exitEvent = NSEvent.enterExitEvent(
                    with: .mouseExited,
                    location: windowPoint,
                    modifierFlags: [],
                    timestamp: now,
                    windowNumber: panel.windowNumber,
                    context: nil,
                    eventNumber: 99,
                    trackingNumber: Int(bitPattern: areaPtr),
                    userData: nil
                ) {
                    if let ownerResponder = area.owner as? NSResponder {
                        ownerResponder.mouseExited(with: exitEvent)
                    }
                }
            }
            for sub in view.subviews {
                deliverExits(sub)
            }
        }
        deliverExits(rootView)
        try await Task.sleep(for: .milliseconds(25))
    }

    /// Simulates a live pointer transition from `fromPoint` to `toPoint` without resetting
    /// `ClipboardHoverPreviewController` or tearing down primed tracking areas between rows.
    /// When `enterBeforeExit` is `true`, tracking areas containing `toPoint` receive `.mouseEntered`
    /// in the same frame immediately before tracking areas containing `fromPoint` receive `.mouseExited`
    /// (matching AppKit/SwiftUI top-down ordering on upward cursor movement from Row N+1 to Row N).
    private func dispatchLiveVerticalTransition(
        from fromPoint: NSPoint,
        to toPoint: NSPoint,
        enterBeforeExit: Bool,
        in panel: NSPanel,
        rootView: NSView
    ) async throws {
        let now = ProcessInfo.processInfo.systemUptime
        (panel as? SyntheticCursorTestPanel)?.syntheticMouseLocation = toPoint
        var toEnter: [NSTrackingArea] = []
        var toExit: [NSTrackingArea] = []

        func classify(_ view: NSView) {
            for area in view.trackingAreas {
                guard area.options.contains(.activeAlways),
                      area.options.contains(.mouseEnteredAndExited) else {
                    continue
                }
                let effectiveRect = area.options.contains(.inVisibleRect)
                    ? view.bounds.intersection(view.visibleRect)
                    : area.rect
                guard !effectiveRect.isEmpty else { continue }
                let winRect = view.convert(effectiveRect, to: nil)
                let wasInside = winRect.contains(fromPoint)
                let isInside = winRect.contains(toPoint)
                if isInside && !wasInside {
                    toEnter.append(area)
                } else if wasInside && !isInside {
                    toExit.append(area)
                }
            }
            for sub in view.subviews {
                classify(sub)
            }
        }
        classify(rootView)

        func send(_ type: NSEvent.EventType, to areas: [NSTrackingArea], at location: NSPoint, eventNumber: Int) {
            for area in areas {
                let areaPtr = Unmanaged.passUnretained(area).toOpaque()
                guard let event = NSEvent.enterExitEvent(
                    with: type,
                    location: location,
                    modifierFlags: [],
                    timestamp: now,
                    windowNumber: panel.windowNumber,
                    context: nil,
                    eventNumber: eventNumber,
                    trackingNumber: Int(bitPattern: areaPtr),
                    userData: nil
                ), let ownerResponder = area.owner as? NSResponder else {
                    continue
                }
                if type == .mouseEntered {
                    ownerResponder.mouseEntered(with: event)
                } else {
                    ownerResponder.mouseExited(with: event)
                }
            }
        }

        if enterBeforeExit {
            send(.mouseEntered, to: toEnter, at: toPoint, eventNumber: 201)
            send(.mouseExited, to: toExit, at: toPoint, eventNumber: 202)
        } else {
            send(.mouseExited, to: toExit, at: toPoint, eventNumber: 201)
            send(.mouseEntered, to: toEnter, at: toPoint, eventNumber: 202)
        }

        try await dispatchInactiveHover(
            at: toPoint,
            in: panel,
            rootView: rootView,
            sendEnter: false
        )
    }

    // MARK: - Sub-case A: Drop Shelf hover over icon/filename & row in inactive LSUIElement app

    @Test("Sub-case A: Drop Shelf hover over icon/filename (DraggableShelfItemNSView) & row body in inactive non-activating panel")
    func testDropShelfHoverPreviewInInactiveNonActivatingPanel() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            try await runDropShelfHoverPreviewInInactiveNonActivatingPanel()
        }
    }

    private func runDropShelfHoverPreviewInInactiveNonActivatingPanel() async throws {
        ClipboardHoverPreviewController.shared.forceHide()
        defer { ClipboardHoverPreviewController.shared.forceHide() }

        let suiteName = TestDefaults.uniqueName("hover_delivery_shelf")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_hover_delivery_shelf_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sampleFileURL = tmpDir.appendingPathComponent("preview_sample.txt")
        try Data("Drop Shelf Preview Body Line 1\nLine 2\nLine 3".utf8).write(to: sampleFileURL)

        let shelfItem = ShelfFileItem(
            name: "preview_sample.txt",
            sizeDescription: "44 B",
            fileExtension: "txt",
            filePath: sampleFileURL.path
        )

        let storage = ScopedPluginStorage(pluginId: "shelf-hover-test", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "shelf-hover-test", customBaseDirectory: tmpDir)
        let shelfState = ShelfPluginState(storage: storage, fileStorage: fileStorage)
        shelfState.files = [shelfItem]

        let store = PurahWorkspaceStore(userDefaults: defaults)
        if let idx = store.pods.firstIndex(where: { $0.id == "shelf" }) {
            store.pods[idx].isEnabled = true
            store.pods[idx].edge = .right
            store.pods[idx].range = NormalizedRange(start: 0.0, length: 1.0)
        }
        store.activateDrawer(podId: "shelf", itemId: nil)
        let shelfRoot = DropShelfDrawerView(state: shelfState, store: store)
            .frame(width: 340, height: 320)
            .environment(\.colorScheme, .dark)

        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelFrame = NSRect(x: visibleRect.maxX - 360, y: visibleRect.midY - 160, width: 340, height: 320)
        let panel = makeInactiveNonActivatingPanel(frame: panelFrame)

        let hostingView = NSHostingView(rootView: shelfRoot)
        hostingView.frame = NSRect(origin: .zero, size: panelFrame.size)
        hostingView.wantsLayer = true
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }

        hostingView.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        forceUpdateAllTrackingAreas(in: hostingView)
        try await Task.sleep(for: .milliseconds(100))

        let rootForWalk = panel.contentView?.superview ?? hostingView

        let dragViews = collectSubviews(in: hostingView).compactMap { $0 as? DraggableShelfItemNSView }
        let dragView = try #require(dragViews.first(where: { $0.bounds.width > 10 }), "Expected visible DraggableShelfItemNSView")
        let dragWinRect = dragView.convert(dragView.bounds, to: nil)
        let iconFilenamePoint = NSPoint(x: dragWinRect.minX + min(24, dragWinRect.width * 0.5), y: dragWinRect.midY)
        let rowBodyPoint = NSPoint(x: min(dragWinRect.maxX + 40, panelFrame.width - 60), y: dragWinRect.midY)

        #expect(!NSApp.isActive, "Test precondition: LSUIElement app must be inactive")
        #expect(!panel.isKeyWindow, "Test precondition: non-activating panel must not be key")

        // Ensure clean unhovered starting state regardless of physical cursor position
        ClipboardHoverPreviewController.shared.forceHide()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        try await Task.sleep(for: .milliseconds(40))

        // A1: DraggableShelfItemNSView sits on top of icon/filename (hitTest == DraggableShelfItemNSView).
        // When NSApp.isActive == false, AppKit ONLY delivers mouseEntered to .activeAlways tracking areas.
        let dragViewAreas = collectTrackingAreas(in: dragView)
        let dragViewHasActiveAlways = dragView.trackingAreas.contains { $0.options.contains(.activeAlways) }
        let dragAreaIDs = Set(dragView.trackingAreas.map { ObjectIdentifier($0) })

        try await dispatchInactiveHover(
            at: iconFilenamePoint,
            in: panel,
            rootView: rootForWalk,
            onlyTrackingAreas: dragAreaIDs
        )
        try await Task.sleep(for: .milliseconds(250))

        let previewFromDragViewHover = findHoverPreviewPanel()

        #expect(
            dragViewHasActiveAlways,
            "DraggableShelfItemNSView tracking area must use .activeAlways so hover works when Purah is inactive (actual: \(dragViewAreas))"
        )
        #expect(
            previewFromDragViewHover?.isVisible == true && (previewFromDragViewHover?.alphaValue ?? 0) > 0.9,
            "Hovering Drop Shelf icon/filename (DraggableShelfItemNSView) in inactive panel must show visible preview panel"
        )

        // A2: Row body outside DraggableShelfItemNSView (hits ShelfFileRowView .onPurahHover)
        ClipboardHoverPreviewController.shared.forceHide()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        try await Task.sleep(for: .milliseconds(50))

        try await dispatchInactiveHover(at: rowBodyPoint, in: panel, rootView: rootForWalk)
        try await Task.sleep(for: .milliseconds(250))

        let previewAfterRowHover = findHoverPreviewPanel()

        #expect(
            previewAfterRowHover?.isVisible == true && (previewAfterRowHover?.alphaValue ?? 0) > 0.9,
            "Hovering Drop Shelf row body in inactive panel must show visible preview panel (isVisible=\(previewAfterRowHover?.isVisible ?? false), alpha=\(previewAfterRowHover?.alphaValue ?? -1))"
        )
    }

    // MARK: - Sub-case B: Clipboard card hover in inactive LSUIElement app with .purahContextMenu & PassThroughHostingView

    @Test("Sub-case B: Clipboard card hover in inactive PassThroughHostingView with outer + inner .purahContextMenu overlays")
    func testClipboardCardHoverInPassThroughHostingView() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            try await runClipboardCardHoverInPassThroughHostingView()
        }
    }

    private func runClipboardCardHoverInPassThroughHostingView() async throws {
        ClipboardHoverPreviewController.shared.forceHide()
        defer { ClipboardHoverPreviewController.shared.forceHide() }

        let (service, cleanupService) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanupService() }

        let suiteName = TestDefaults.uniqueName("hover_delivery_clip_pt")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_hover_delivery_clip_pt_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let textItem = ClipboardItem(
            id: "clip-hover-pt-1",
            type: .text("Clipboard Hover Preview PassThroughHostingView Test\nSecond line\nThird line")
        )
        service.addItem(textItem)

        let storage = ScopedPluginStorage(pluginId: "clipboard-hover-pt", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "clipboard-hover-pt", customBaseDirectory: tmpDir)
        let clipState = ClipboardPluginState(storage: storage, service: service)
        clipState.items = [textItem]

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let clipPod = store.pods.first(where: { $0.id == "clipboard" }) ?? store.pods[0]
        store.activateDrawer(podId: clipPod.id, itemId: nil)

        let context = PurahPluginContext(
            pod: clipPod,
            edge: clipPod.edge,
            railWidth: 8,
            slotHeight: 360,
            drawerWidth: 280,
            isExpanded: true,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            storage: storage,
            fileStorage: fileStorage,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        let outerEntries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(id: "outer-pin", title: "Pin Drawer", showsCheckmark: false, action: {}))
        ]
        let drawerRoot = ClipboardFullDrawerView(state: clipState, context: context)
            .frame(width: 280, height: 320)
            .purahContextMenu(outerEntries, store: store)
            .environment(\.colorScheme, .dark)

        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelFrame = NSRect(x: visibleRect.minX, y: visibleRect.minY, width: 420, height: visibleRect.height)
        let panel = makeInactiveNonActivatingPanel(frame: panelFrame)

        let hostingView = PassThroughHostingView(rootView: drawerRoot, edge: clipPod.edge, store: store)
        hostingView.frame = NSRect(origin: .zero, size: panelFrame.size)
        hostingView.wantsLayer = true
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }

        hostingView.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        forceUpdateAllTrackingAreas(in: hostingView)
        try await Task.sleep(for: .milliseconds(100))

        let rootForWalk = panel.contentView?.superview ?? hostingView

        let contextCatchers = collectSubviews(in: hostingView).compactMap { $0 as? PurahContextMenuCatcherView }
        let cardCatcher = contextCatchers.first(where: { $0.convert($0.bounds, to: nil).height < 250 })
        let cardWinRect = cardCatcher.map { $0.convert($0.bounds, to: nil) }
            ?? NSRect(x: 16, y: panelFrame.height - 60, width: 240, height: 60)
        let cardCenter = NSPoint(x: cardWinRect.midX, y: cardWinRect.midY)

        // B1: PassThroughHostingView must not register a duplicate self-owned tracking area on top of NSHostingView's internal one.
        let hostingAreasOwnedBySelf = hostingView.trackingAreas.filter { $0.owner === hostingView }
        #expect(
            hostingAreasOwnedBySelf.count <= 1,
            "PassThroughHostingView must not create a duplicate self-owned NSTrackingArea (found \(hostingAreasOwnedBySelf.count))"
        )

        // B2: Hover with mouseMoved ONLY (no mouseEntered at all — mirrors ignoresMouseEvents true->false under cursor)
        ClipboardHoverPreviewController.shared.forceHide()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        panel.ignoresMouseEvents = false
        try await Task.sleep(for: .milliseconds(40))
        try await dispatchInactiveHover(
            at: cardCenter,
            in: panel,
            rootView: rootForWalk,
            sendEnter: false
        )
        try await Task.sleep(for: .milliseconds(250))
        let p2 = findHoverPreviewPanel()
        let moveOnlyVisible = p2?.isVisible ?? false
        let moveOnlyAlpha = p2?.alphaValue ?? -1

        // B3 (positive control): Authentic mouseEntered + mouseMoved with outer + inner .purahContextMenu overlays
        ClipboardHoverPreviewController.shared.forceHide()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        panel.ignoresMouseEvents = false
        try await Task.sleep(for: .milliseconds(40))
        try await dispatchInactiveHover(
            at: cardCenter,
            in: panel,
            rootView: rootForWalk,
            sendEnter: true
        )
        try await Task.sleep(for: .milliseconds(250))

        let p3 = findHoverPreviewPanel()
        let fullEnterVisible = p3?.isVisible ?? false
        let fullEnterAlpha = p3?.alphaValue ?? -1

        #expect(
            fullEnterVisible && fullEnterAlpha > 0.9,
            "Positive control: Clipboard card hover with authentic enter + move must show visible preview panel (got isVisible=\(fullEnterVisible), alpha=\(fullEnterAlpha))"
        )
        #expect(
            moveOnlyVisible && moveOnlyAlpha > 0.9,
            "Clipboard card hover when mouseMoved arrives without prior mouseEntered (e.g. ignoresMouseEvents true->false under cursor) must show visible preview panel (got isVisible=\(moveOnlyVisible), alpha=\(moveOnlyAlpha))"
        )
    }

    // MARK: - Sub-case C: ClipboardHoverPreviewController alpha == 0 short-circuit & fade race

    @Test("Sub-case C: ClipboardHoverPreviewController recovers when panel isVisible == true with alpha == 0 (Clipboard & Drop Shelf)")
    func testHoverPreviewControllerAlphaZeroShortCircuitAndFadeRace() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            try await runHoverPreviewControllerAlphaZeroShortCircuitAndFadeRace()
        }
    }

    private func runHoverPreviewControllerAlphaZeroShortCircuitAndFadeRace() async throws {
        ClipboardHoverPreviewController.shared.forceHide()
        defer { ClipboardHoverPreviewController.shared.forceHide() }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_hover_alpha_race_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let shelfFileURL = tmpDir.appendingPathComponent("race_sample.txt")
        try Data("Shelf alpha race content".utf8).write(to: shelfFileURL)
        let shelfFile = ShelfFileItem(
            name: "race_sample.txt",
            sizeDescription: "24 B",
            fileExtension: "txt",
            filePath: shelfFileURL.path
        )

        let item = ClipboardItem(
            id: "alpha-race-item-1",
            type: .text("Alpha race regression item\nLine 2\nLine 3")
        )
        let palette = ThemeManager.shared.palette

        // C1: Clipboard item — show initially, verify visible at alpha > 0.9
        ClipboardHoverPreviewController.shared.show(
            item: item,
            edge: .right,
            palette: palette,
            drawerWidth: 320,
            dwell: 0.02
        )
        try await Task.sleep(for: .milliseconds(280))

        let panel = try #require(findHoverPreviewPanel(), "Expected preview NSPanel to exist after initial show()")
        #expect(panel.isVisible == true)
        #expect(panel.alphaValue > 0.9)

        // C2: Simulate stalled/interrupted fade-in (panel.isVisible == true, activeItemId == item.id, alphaValue == 0.0).
        panel.alphaValue = 0.0
        ClipboardHoverPreviewController.shared.show(
            item: item,
            edge: .right,
            palette: palette,
            drawerWidth: 320,
            dwell: 0.02
        )
        try await Task.sleep(for: .milliseconds(280))

        #expect(
            panel.isVisible == true && panel.alphaValue > 0.9,
            "Clipboard show(item:) must recover when panel.isVisible == true but alphaValue == 0.0 (got alpha=\(panel.alphaValue))"
        )

        // C3: Same short-circuit guard on Drop Shelf show(shelfFile:)
        ClipboardHoverPreviewController.shared.forceHide()
        try await Task.sleep(for: .milliseconds(50))

        ClipboardHoverPreviewController.shared.show(
            shelfFile: shelfFile,
            edge: .right,
            palette: palette,
            drawerWidth: 320
        )
        try await Task.sleep(for: .milliseconds(320))
        #expect(panel.isVisible == true && panel.alphaValue > 0.9)

        panel.alphaValue = 0.0
        ClipboardHoverPreviewController.shared.show(
            shelfFile: shelfFile,
            edge: .right,
            palette: palette,
            drawerWidth: 320
        )
        try await Task.sleep(for: .milliseconds(320))
        #expect(
            panel.isVisible == true && panel.alphaValue > 0.9,
            "Drop Shelf show(shelfFile:) must recover when panel.isVisible == true but alphaValue == 0.0 (got alpha=\(panel.alphaValue))"
        )
    }

    // MARK: - Sub-case D: Multi-Row Hover Isolation (macOS 14+ clipsToBounds == false + .inVisibleRect regression)

    /// Identifies the `ClipboardItem.id` owned by each `PurahActiveHoverNSView` once and caches by
    /// view identity so spatial hover probes can verify exact card-to-preview correspondence without
    /// relying on accessibility tree availability in headless/inactive panels.
    private func resolveHoverViewItemMap(
        in scrollView: NSScrollView,
        cache: inout [ObjectIdentifier: String]
    ) async throws -> [String: PurahActiveHoverNSView] {
        let hoverViews = collectSubviews(in: scrollView).compactMap { $0 as? PurahActiveHoverNSView }
            .filter { !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 10 && $0.bounds.height > 10 }

        var byItemId: [String: PurahActiveHoverNSView] = [:]
        for hv in hoverViews {
            let oid = ObjectIdentifier(hv)
            if let cachedId = cache[oid] {
                byItemId[cachedId] = hv
                continue
            }
            ClipboardHoverPreviewController.shared.forceHide()
            hv.resetHoverState()
            hv.onHover?(true)
            var detectedId: String? = nil
            for _ in 0..<24 {
                try await Task.sleep(for: .milliseconds(20))
                if let activeId = ClipboardHoverPreviewController.shared.activeItemId {
                    detectedId = activeId
                    break
                }
            }
            if let detectedId {
                cache[oid] = detectedId
                byItemId[detectedId] = hv
            }
            hv.onHover?(false)
            ClipboardHoverPreviewController.shared.forceHide()
        }
        return byItemId
    }

    @Test("Sub-case D1: Multi-row ClipboardFullDrawerView inside AmbientRailStripView isolates hover unscrolled, scrolled, and clipped-out")
    func testMultiRowClipboardHoverIsolationInAmbientRailStripView() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            try await runMultiRowClipboardHoverIsolationInAmbientRailStripView()
        }
    }

    private func runMultiRowClipboardHoverIsolationInAmbientRailStripView() async throws {
        ClipboardHoverPreviewController.shared.forceHide()
        defer { ClipboardHoverPreviewController.shared.forceHide() }

        let (service, cleanupService) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanupService() }

        let suiteName = TestDefaults.uniqueName("hover_multirow_clip_rail")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let items: [ClipboardItem] = (0..<14).map { idx in
            let repeated = String(repeating: "payload-\(idx)-abcdefghij ", count: 1 + (idx % 4) * 3)
            return ClipboardItem(
                id: "item-\(idx)",
                type: .text("Item \(idx) :: \(repeated)")
            )
        }
        for item in items.reversed() {
            service.addItem(item)
        }

        let storage = ScopedPluginStorage(pluginId: "clipboard-multirow-rail", defaults: defaults)
        let clipState = ClipboardPluginState(storage: storage, service: service)
        clipState.items = items

        let originalClipboardPlugin = PluginRegistry.shared.plugin(for: "clipboard")
        let testClipboardPlugin = ClipboardPlugin(state: clipState)
        PluginRegistry.shared.register(testClipboardPlugin)
        defer {
            if let originalClipboardPlugin {
                PluginRegistry.shared.register(originalClipboardPlugin)
            }
        }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        if let idx = store.pods.firstIndex(where: { $0.id == "clipboard" }) {
            store.pods[idx].isEnabled = true
            store.pods[idx].edge = .left
        }
        store.activateDrawer(podId: "clipboard", itemId: nil)

        let windowWidth: CGFloat = 420
        let windowHeight: CGFloat = 1083
        let rootView = AmbientRailStripView(edge: .left, store: store)
            .ignoresSafeArea()
            .environment(\.colorScheme, .dark)

        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: windowHeight)
        let panelFrame = NSRect(x: visibleRect.minX, y: visibleRect.minY, width: windowWidth, height: windowHeight)
        let panel = makeInactiveNonActivatingPanel(frame: panelFrame)

        let hostingView = PassThroughHostingView(rootView: rootView, edge: .left, store: store)
        hostingView.frame = NSRect(origin: .zero, size: panelFrame.size)
        hostingView.wantsLayer = true
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }

        hostingView.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        forceUpdateAllTrackingAreas(in: hostingView)
        try await Task.sleep(for: .milliseconds(200))

        let rootForWalk = panel.contentView?.superview ?? hostingView
        let scrollView = try #require(
            collectSubviews(in: hostingView).compactMap({ $0 as? NSScrollView }).first,
            "Expected NSScrollView inside ClipboardFullDrawerView"
        )

        var itemIdCache: [ObjectIdentifier: String] = [:]

        func assertExactHover(
            for itemId: String,
            in itemMap: [String: PurahActiveHoverNSView],
            scrollPhase: String
        ) async throws {
            let clipWinRect = scrollView.contentView.convert(scrollView.contentView.bounds, to: nil)
            let targetView = try #require(
                itemMap[itemId],
                "[\(scrollPhase)] Expected materialized PurahActiveHoverNSView for \(itemId) (found: \(itemMap.keys.sorted()))"
            )
            let rawCardWinRect = targetView.convert(targetView.bounds, to: nil)
            let visibleTargetRect = rawCardWinRect.intersection(clipWinRect)
            #expect(
                !visibleTargetRect.isEmpty,
                "[\(scrollPhase)] Expected \(itemId) to intersect ScrollView clip rect \(clipWinRect) (raw=\(rawCardWinRect))"
            )
            let hoverPoint = NSPoint(x: visibleTargetRect.midX, y: visibleTargetRect.midY)

            ClipboardHoverPreviewController.shared.forceHide()
            hostingView.teardownPrimedHoverTracking()
            try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
            try await Task.sleep(for: .milliseconds(40))

            hostingView.primeHoverTrackingIfNeeded(at: hoverPoint)
            try await dispatchInactiveHover(
                at: hoverPoint,
                in: panel,
                rootView: rootForWalk,
                sendEnter: true
            )
            try await Task.sleep(for: .milliseconds(220))

            let hoverViews = collectSubviews(in: hostingView).compactMap { $0 as? PurahActiveHoverNSView }
            let allHoverViewsClip = hoverViews.allSatisfy(\.clipsToBounds)
            #expect(
                allHoverViewsClip,
                "[\(scrollPhase)] Every PurahActiveHoverNSView must enable clipsToBounds = true"
            )
            let enteredViews = hoverViews.filter(\.isPointerInside)
            #expect(
                enteredViews.count == 1,
                "[\(scrollPhase)] Hovering \(itemId) at \(hoverPoint) must activate strictly 1 PurahActiveHoverNSView (got \(enteredViews.count))"
            )
            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == itemId,
                "[\(scrollPhase)] Expected activeItemId == \(itemId), got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId))"
            )
        }

        // 1. Unscrolled (scrollY = 0): hover Item 0, Item 3, Item 4
        let unscrolledMap = try await resolveHoverViewItemMap(in: scrollView, cache: &itemIdCache)
        for idx in [0, 3, 4] {
            try await assertExactHover(for: "item-\(idx)", in: unscrolledMap, scrollPhase: "unscrolled")
        }

        // 1b. Live sequential vertical transition (Item 0 -> Item 1 -> Item 0) WITHOUT forceHide()
        // or teardownPrimedHoverTracking() between steps, including upward motion where Row 0
        // receives mouseEntered in the same frame before Row 1 receives mouseExited.
        do {
            let unscrolledClipWinRect = scrollView.contentView.convert(scrollView.contentView.bounds, to: nil)
            let item0View = try #require(unscrolledMap["item-0"], "Expected materialized PurahActiveHoverNSView for item-0")
            let item1View = try #require(unscrolledMap["item-1"], "Expected materialized PurahActiveHoverNSView for item-1")
            let item0Rect = item0View.convert(item0View.bounds, to: nil).intersection(unscrolledClipWinRect)
            let item1Rect = item1View.convert(item1View.bounds, to: nil).intersection(unscrolledClipWinRect)
            #expect(!item0Rect.isEmpty && !item1Rect.isEmpty)
            let item0Point = NSPoint(x: item0Rect.midX, y: item0Rect.midY)
            let item1Point = NSPoint(x: item1Rect.midX, y: item1Rect.midY)

            // Seed initial hover on Item 0 cleanly once
            ClipboardHoverPreviewController.shared.forceHide()
            hostingView.teardownPrimedHoverTracking()
            try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
            try await Task.sleep(for: .milliseconds(40))

            hostingView.primeHoverTrackingIfNeeded(at: item0Point)
            try await dispatchInactiveHover(at: item0Point, in: panel, rootView: rootForWalk, sendEnter: true)
            try await Task.sleep(for: .milliseconds(250))

            let enteredAt0 = collectSubviews(in: hostingView).compactMap { $0 as? PurahActiveHoverNSView }.filter(\.isPointerInside)
            let panelAt0 = findHoverPreviewPanel()
            #expect(enteredAt0.count == 1, "[live-transition] Initial hover on item-0 must activate strictly 1 view (got \(enteredAt0.count))")
            #expect(ClipboardHoverPreviewController.shared.activeItemId == "item-0")
            #expect(panelAt0?.isVisible == true && (panelAt0?.alphaValue ?? 0) > 0.9)

            // Downward live move: Item 0 -> Item 1 (no forceHide / no teardown)
            try await dispatchLiveVerticalTransition(
                from: item0Point,
                to: item1Point,
                enterBeforeExit: false,
                in: panel,
                rootView: rootForWalk
            )
            try await Task.sleep(for: .milliseconds(250))

            let enteredAt1 = collectSubviews(in: hostingView).compactMap { $0 as? PurahActiveHoverNSView }.filter(\.isPointerInside)
            let panelAt1 = findHoverPreviewPanel()
            #expect(enteredAt1.count == 1, "[live-transition] Downward item-0 -> item-1 must activate strictly 1 view (got \(enteredAt1.count))")
            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == "item-1",
                "[live-transition] Downward item-0 -> item-1 must hand off activeItemId to item-1 (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
            )
            #expect(
                panelAt1?.isVisible == true && (panelAt1?.alphaValue ?? 0) > 0.9,
                "[live-transition] Downward item-0 -> item-1 must keep preview panel visible (isVisible=\(panelAt1?.isVisible ?? false), alpha=\(panelAt1?.alphaValue ?? -1))"
            )

            // Upward live move: Item 1 -> Item 0 where Row 0 enters BEFORE Row 1 exits in the same frame
            try await dispatchLiveVerticalTransition(
                from: item1Point,
                to: item0Point,
                enterBeforeExit: true,
                in: panel,
                rootView: rootForWalk
            )
            try await Task.sleep(for: .milliseconds(250))

            let enteredBackAt0 = collectSubviews(in: hostingView).compactMap { $0 as? PurahActiveHoverNSView }.filter(\.isPointerInside)
            let panelBackAt0 = findHoverPreviewPanel()
            #expect(enteredBackAt0.count == 1, "[live-transition] Upward item-1 -> item-0 must activate strictly 1 view (got \(enteredBackAt0.count))")
            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == "item-0",
                "[live-transition] Upward item-1 -> item-0 (enter before exit) must hand off activeItemId to item-0 (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
            )
            #expect(
                panelBackAt0?.isVisible == true && (panelBackAt0?.alphaValue ?? 0) > 0.9,
                "[live-transition] Upward item-1 -> item-0 (enter before exit) must keep preview panel visible (isVisible=\(panelBackAt0?.isVisible ?? false), alpha=\(panelBackAt0?.alphaValue ?? -1))"
            )
        }

        // 2. Scrolled (scrollY = 150pt): hover Item 2, Item 5, Item 6
        let clipView = scrollView.contentView
        let targetScrollY: CGFloat = clipView.isFlipped
            ? 150.0
            : max(0, (scrollView.documentView?.bounds.height ?? 500) - clipView.bounds.height - 150.0)
        clipView.scroll(to: NSPoint(x: 0, y: targetScrollY))
        scrollView.reflectScrolledClipView(clipView)
        hostingView.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        forceUpdateAllTrackingAreas(in: hostingView)
        try await Task.sleep(for: .milliseconds(200))

        let scrolledMap = try await resolveHoverViewItemMap(in: scrollView, cache: &itemIdCache)
        for idx in [2, 5, 6] {
            try await assertExactHover(for: "item-\(idx)", in: scrolledMap, scrollPhase: "scrolled-150pt")
        }

        // 3. Clipped-out portion below ScrollView bottom edge must NOT trigger hover
        let clipWinRect = clipView.convert(clipView.bounds, to: nil)
        let scrolledHoverViews = collectSubviews(in: hostingView).compactMap { $0 as? PurahActiveHoverNSView }
        let clippedCard = try #require(
            scrolledHoverViews.first(where: { hv in
                let winBounds = hv.convert(hv.bounds, to: nil)
                return winBounds.minY < clipWinRect.minY - 2.0 && winBounds.maxY > clipWinRect.minY
            }) ?? scrolledHoverViews.first(where: { hv in
                let winBounds = hv.convert(hv.bounds, to: nil)
                return winBounds.minY < clipWinRect.minY - 2.0
            }),
            "Expected at least one card extending below ScrollView bottom edge (clipWinRect=\(clipWinRect))"
        )
        let clippedWinBounds = clippedCard.convert(clippedCard.bounds, to: nil)
        let clippedOutTop = min(clippedWinBounds.maxY, clipWinRect.minY)
        let clippedOutPoint = NSPoint(
            x: clippedWinBounds.midX,
            y: (clippedWinBounds.minY + clippedOutTop) / 2.0
        )
        #expect(clippedOutPoint.y < clipWinRect.minY, "Probe point must lie strictly below ScrollView bottom edge")

        ClipboardHoverPreviewController.shared.forceHide()
        hostingView.teardownPrimedHoverTracking()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        try await Task.sleep(for: .milliseconds(40))

        hostingView.primeHoverTrackingIfNeeded(at: clippedOutPoint)
        try await dispatchInactiveHover(
            at: clippedOutPoint,
            in: panel,
            rootView: rootForWalk,
            sendEnter: true
        )
        try await Task.sleep(for: .milliseconds(220))

        let hoverViewsAfterClippedProbe = collectSubviews(in: hostingView).compactMap { $0 as? PurahActiveHoverNSView }
        let enteredAfterClippedProbe = hoverViewsAfterClippedProbe.filter(\.isPointerInside)
        #expect(
            enteredAfterClippedProbe.isEmpty,
            "Hovering below ScrollView bottom edge over clipped-out card region must not trigger hover (got \(enteredAfterClippedProbe.count) active)"
        )
        #expect(
            ClipboardHoverPreviewController.shared.activeItemId == nil,
            "Hovering clipped-out card region must leave activeItemId == nil (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
        )
    }

    @Test("Sub-case D2: Multi-row DropShelfDrawerView (5 distinct files) isolates hover across DraggableShelfItemNSView and row body")
    func testMultiRowDropShelfHoverIsolation() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            try await runMultiRowDropShelfHoverIsolation()
        }
    }

    private func runMultiRowDropShelfHoverIsolation() async throws {
        ClipboardHoverPreviewController.shared.forceHide()
        defer { ClipboardHoverPreviewController.shared.forceHide() }

        let suiteName = TestDefaults.uniqueName("hover_multirow_shelf")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_hover_multirow_shelf_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var shelfFiles: [ShelfFileItem] = []
        for idx in 0..<5 {
            let name = "shelf_file_\(idx).txt"
            let content = Data("Distinct shelf preview body for file #\(idx)\nLine 2".utf8)
            let url = tmpDir.appendingPathComponent(name)
            try content.write(to: url)
            shelfFiles.append(
                ShelfFileItem(
                    id: "shelf-file-\(idx)",
                    name: name,
                    sizeDescription: "\(content.count) B",
                    fileExtension: "txt",
                    filePath: url.path
                )
            )
        }

        let storage = ScopedPluginStorage(pluginId: "shelf-multirow-test", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "shelf-multirow-test", customBaseDirectory: tmpDir)
        let shelfState = ShelfPluginState(storage: storage, fileStorage: fileStorage)
        shelfState.files = shelfFiles

        let store = PurahWorkspaceStore(userDefaults: defaults)
        if let idx = store.pods.firstIndex(where: { $0.id == "shelf" }) {
            store.pods[idx].isEnabled = true
            store.pods[idx].edge = .right
            store.pods[idx].range = NormalizedRange(start: 0.0, length: 1.0)
        }
        store.activateDrawer(podId: "shelf", itemId: nil)
        let shelfRoot = DropShelfDrawerView(state: shelfState, store: store)
            .frame(width: 340, height: 360)
            .environment(\.colorScheme, .dark)

        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelFrame = NSRect(x: visibleRect.maxX - 360, y: visibleRect.midY - 180, width: 340, height: 360)
        let panel = makeInactiveNonActivatingPanel(frame: panelFrame)

        let hostingView = PassThroughHostingView(rootView: shelfRoot, edge: .right, store: store)
        hostingView.frame = NSRect(origin: .zero, size: panelFrame.size)
        hostingView.wantsLayer = true
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }

        hostingView.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        forceUpdateAllTrackingAreas(in: hostingView)
        try await Task.sleep(for: .milliseconds(150))

        let rootForWalk = panel.contentView?.superview ?? hostingView
        let scrollView = try #require(
            collectSubviews(in: hostingView).compactMap({ $0 as? NSScrollView }).first,
            "Expected NSScrollView inside DropShelfDrawerView"
        )
        let rowDragViews = collectSubviews(in: scrollView).compactMap { $0 as? DraggableShelfItemNSView }
        let rowHoverViews = collectSubviews(in: scrollView).compactMap { $0 as? PurahActiveHoverNSView }

        #expect(rowDragViews.count == 5, "Expected 5 row DraggableShelfItemNSViews (got \(rowDragViews.count))")
        #expect(rowHoverViews.count == 5, "Expected 5 row PurahActiveHoverNSViews (got \(rowHoverViews.count))")
        let allDragViewsClip = rowDragViews.allSatisfy(\.clipsToBounds)
        let allRowHoverViewsClip = rowHoverViews.allSatisfy(\.clipsToBounds)
        #expect(allDragViewsClip, "Every DraggableShelfItemNSView must enable clipsToBounds = true")
        #expect(allRowHoverViewsClip, "Every PurahActiveHoverNSView must enable clipsToBounds = true")

        let file1DragView = try #require(rowDragViews.first(where: { $0.file.id == "shelf-file-1" }))
        let file3DragView = try #require(rowDragViews.first(where: { $0.file.id == "shelf-file-3" }))

        let file1WinRect = file1DragView.convert(file1DragView.bounds, to: nil)
        let file1IconPoint = NSPoint(x: file1WinRect.minX + min(24, file1WinRect.width * 0.5), y: file1WinRect.midY)

        let file3WinRect = file3DragView.convert(file3DragView.bounds, to: nil)
        let file3RowBodyPoint = NSPoint(x: min(file3WinRect.maxX + 40, panelFrame.width - 60), y: file3WinRect.midY)

        // 1. Hover File 1's icon/filename (DraggableShelfItemNSView)
        ClipboardHoverPreviewController.shared.forceHide()
        hostingView.teardownPrimedHoverTracking()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        panel.ignoresMouseEvents = false
        try await Task.sleep(for: .milliseconds(40))

        hostingView.primeHoverTrackingIfNeeded(at: file1IconPoint)
        try await dispatchInactiveHover(
            at: file1IconPoint,
            in: panel,
            rootView: rootForWalk,
            sendEnter: true
        )
        try await Task.sleep(for: .milliseconds(250))

        let activeDragViewsOnFile1 = rowDragViews.filter(\.isPointerInside)
        let activeRowHoverViewsOnFile1 = rowHoverViews.filter(\.isPointerInside)
        #expect(
            activeDragViewsOnFile1.count == 1 && activeDragViewsOnFile1.first?.file.id == "shelf-file-1",
            "Hovering File 1 icon/filename must activate strictly 1 DraggableShelfItemNSView for shelf-file-1 (got \(activeDragViewsOnFile1.map(\.file.id)))"
        )
        #expect(
            activeRowHoverViewsOnFile1.count == 1,
            "Hovering File 1 icon/filename must activate strictly 1 row PurahActiveHoverNSView (got \(activeRowHoverViewsOnFile1.count))"
        )
        #expect(
            ClipboardHoverPreviewController.shared.activeItemId == "shelf-file-1",
            "Hovering File 1 must preview shelf-file-1, never shelf-file-4 (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
        )

        // 2. Hover File 3's row body (outside DraggableShelfItemNSView)
        ClipboardHoverPreviewController.shared.forceHide()
        hostingView.teardownPrimedHoverTracking()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        panel.ignoresMouseEvents = false
        try await Task.sleep(for: .milliseconds(40))

        hostingView.primeHoverTrackingIfNeeded(at: file3RowBodyPoint)
        try await dispatchInactiveHover(
            at: file3RowBodyPoint,
            in: panel,
            rootView: rootForWalk,
            sendEnter: true
        )
        try await Task.sleep(for: .milliseconds(250))

        let activeDragViewsOnFile3 = rowDragViews.filter(\.isPointerInside)
        let activeRowHoverViewsOnFile3 = rowHoverViews.filter(\.isPointerInside)
        #expect(
            activeDragViewsOnFile3.isEmpty,
            "Hovering File 3 row body outside icon/filename must activate 0 DraggableShelfItemNSViews (got \(activeDragViewsOnFile3.map(\.file.id)))"
        )
        #expect(
            activeRowHoverViewsOnFile3.count == 1,
            "Hovering File 3 row body must activate strictly 1 row PurahActiveHoverNSView (got \(activeRowHoverViewsOnFile3.count))"
        )
        #expect(
            ClipboardHoverPreviewController.shared.activeItemId == "shelf-file-3",
            "Hovering File 3 row body must preview shelf-file-3, never shelf-file-4 (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
        )

        // 3. Live sequential vertical transition (shelf-file-1 -> shelf-file-2 -> shelf-file-1)
        // WITHOUT forceHide() or teardownPrimedHoverTracking() between steps, including upward
        // motion where Row 1 enters in the same frame before Row 2 exits.
        let file2DragView = try #require(rowDragViews.first(where: { $0.file.id == "shelf-file-2" }))
        let file2WinRect = file2DragView.convert(file2DragView.bounds, to: nil)
        let file2IconPoint = NSPoint(x: file2WinRect.minX + min(24, file2WinRect.width * 0.5), y: file2WinRect.midY)

        // Seed initial hover on shelf-file-1 cleanly once
        ClipboardHoverPreviewController.shared.forceHide()
        hostingView.teardownPrimedHoverTracking()
        try await dispatchInactiveExit(at: NSPoint(x: -10, y: -10), in: panel, rootView: rootForWalk)
        panel.ignoresMouseEvents = false
        try await Task.sleep(for: .milliseconds(40))

        hostingView.primeHoverTrackingIfNeeded(at: file1IconPoint)
        try await dispatchInactiveHover(at: file1IconPoint, in: panel, rootView: rootForWalk, sendEnter: true)
        try await Task.sleep(for: .milliseconds(250))

        let shelfPanelAt1 = findHoverPreviewPanel()
        #expect(rowHoverViews.filter(\.isPointerInside).count == 1)
        #expect(ClipboardHoverPreviewController.shared.activeItemId == "shelf-file-1")
        #expect(shelfPanelAt1?.isVisible == true && (shelfPanelAt1?.alphaValue ?? 0) > 0.9)

        // Downward live move: shelf-file-1 -> shelf-file-2 (no forceHide / no teardown)
        try await dispatchLiveVerticalTransition(
            from: file1IconPoint,
            to: file2IconPoint,
            enterBeforeExit: false,
            in: panel,
            rootView: rootForWalk
        )
        try await Task.sleep(for: .milliseconds(250))

        let shelfEnteredAt2 = rowHoverViews.filter(\.isPointerInside)
        let shelfDragAt2 = rowDragViews.filter(\.isPointerInside)
        let shelfPanelAt2 = findHoverPreviewPanel()
        #expect(shelfEnteredAt2.count == 1, "[shelf-live-transition] Downward shelf-file-1 -> shelf-file-2 must activate strictly 1 row hover view (got \(shelfEnteredAt2.count))")
        #expect(shelfDragAt2.count == 1 && shelfDragAt2.first?.file.id == "shelf-file-2")
        #expect(
            ClipboardHoverPreviewController.shared.activeItemId == "shelf-file-2",
            "[shelf-live-transition] Downward transition must hand off activeItemId to shelf-file-2 (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
        )
        #expect(
            shelfPanelAt2?.isVisible == true && (shelfPanelAt2?.alphaValue ?? 0) > 0.9,
            "[shelf-live-transition] Downward transition must keep preview panel visible (isVisible=\(shelfPanelAt2?.isVisible ?? false), alpha=\(shelfPanelAt2?.alphaValue ?? -1))"
        )

        // Upward live move: shelf-file-2 -> shelf-file-1 where Row 1 enters BEFORE Row 2 exits in the same frame
        try await dispatchLiveVerticalTransition(
            from: file2IconPoint,
            to: file1IconPoint,
            enterBeforeExit: true,
            in: panel,
            rootView: rootForWalk
        )
        try await Task.sleep(for: .milliseconds(250))

        let shelfEnteredBackAt1 = rowHoverViews.filter(\.isPointerInside)
        let shelfDragBackAt1 = rowDragViews.filter(\.isPointerInside)
        let shelfPanelBackAt1 = findHoverPreviewPanel()
        #expect(shelfEnteredBackAt1.count == 1, "[shelf-live-transition] Upward shelf-file-2 -> shelf-file-1 must activate strictly 1 row hover view (got \(shelfEnteredBackAt1.count))")
        #expect(shelfDragBackAt1.count == 1 && shelfDragBackAt1.first?.file.id == "shelf-file-1")
        #expect(
            ClipboardHoverPreviewController.shared.activeItemId == "shelf-file-1",
            "[shelf-live-transition] Upward transition (enter before exit) must hand off activeItemId to shelf-file-1 (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
        )
        #expect(
            shelfPanelBackAt1?.isVisible == true && (shelfPanelBackAt1?.alphaValue ?? 0) > 0.9,
            "[shelf-live-transition] Upward transition (enter before exit) must keep preview panel visible (isVisible=\(shelfPanelBackAt1?.isVisible ?? false), alpha=\(shelfPanelBackAt1?.alphaValue ?? -1))"
        )
    }

    // MARK: - Sub-case F: Stacked Notes -> Clipboard bezel slide-in must NOT trigger hover preview on rail cursor

    @Test("Sub-case F: Stacked Notes -> Clipboard slide-in does not trigger spurious hover preview when cursor stays on the rail bar")
    func testStackedNotesToClipboardSlideInSuppressesSpuriousRailHoverPreview() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            try await runStackedNotesToClipboardSlideInSuppressesSpuriousRailHoverPreview()
        }
    }

    private func runStackedNotesToClipboardSlideInSuppressesSpuriousRailHoverPreview() async throws {
        ClipboardHoverPreviewController.shared.forceHide()
        defer { ClipboardHoverPreviewController.shared.forceHide() }

        let savedTheme = ThemeManager.shared.activeThemePackId
        let originalClipboardPlugin = PluginRegistry.shared.plugin(for: "clipboard")
        let originalNotesPlugin = PluginRegistry.shared.plugin(for: "notes")
        let originalShelfPlugin = PluginRegistry.shared.plugin(for: "shelf")
        defer {
            ThemeManager.shared.activeThemePackId = savedTheme
            if let originalClipboardPlugin { PluginRegistry.shared.register(originalClipboardPlugin) }
            if let originalNotesPlugin { PluginRegistry.shared.register(originalNotesPlugin) }
            if let originalShelfPlugin { PluginRegistry.shared.register(originalShelfPlugin) }
        }

        let suiteName = TestDefaults.uniqueName("hover_slide_in_rail_guard")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-hover-slide-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (clipService, cleanupClip) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanupClip() }

        let items: [ClipboardItem] = (0..<12).map { idx in
            ClipboardItem(id: "slide-item-\(idx)", type: .text("Stacked clipboard entry #\(idx) content"))
        }
        for item in items.reversed() {
            clipService.addItem(item)
        }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.railBarWidth = 4.0

        let clipState = ClipboardPluginState(
            storage: ScopedPluginStorage(pluginId: "clipboard", defaults: defaults),
            service: clipService
        )
        // Mirrors real user plist where isDecomposed was previously true, while majorGroupId forces composite Stack mode.
        clipState.isDecomposed = true
        clipState.items = items

        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: tempDir.appendingPathComponent("notes", isDirectory: true))
        )
        let shelfState = ShelfPluginState(
            storage: ScopedPluginStorage(pluginId: "shelf", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "shelf", customBaseDirectory: tempDir.appendingPathComponent("shelf", isDirectory: true))
        )

        store.pods = [
            SlotPod(id: "shelf", nameKey: "pod.shelf", defaultName: "Shelf", systemIcon: "tray.fill", edge: .left, range: .init(start: 0.340, length: 0.195), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 35, isEnabled: true, drawerWidth: 260, majorGroupId: "major_left_default"),
            SlotPod(id: "clipboard", nameKey: "pod.clipboard", defaultName: "Clipboard", systemIcon: "doc.on.clipboard.fill", edge: .left, range: .init(start: 0.539, length: 0.190), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 20, isEnabled: true, drawerWidth: 380, majorGroupId: "major_left_default"),
            SlotPod(id: "notes", nameKey: "pod.notes", defaultName: "Notes", systemIcon: "note.text", edge: .left, range: .init(start: 0.732, length: 0.192), ambientStyle: .ghostDot, preferredZone: .goldenAction, ergonomicWeight: 30, isEnabled: true, drawerWidth: 320, majorGroupId: "major_left_default"),
        ]

        let clipPlugin = ClipboardPlugin(state: clipState)
        PluginRegistry.shared.register(DropShelfPlugin(state: shelfState), store: store)
        PluginRegistry.shared.register(clipPlugin, store: store)
        PluginRegistry.shared.register(QuickNotesPlugin(state: notesState), store: store)
        #expect(clipPlugin.isDecomposed(store: store) == false, "Shared Major Pod (Stack) must override clipboard to composite mode")

        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelFrame = NSRect(x: visibleRect.minX, y: visibleRect.minY, width: 580, height: visibleRect.height)
        let panel = makeInactiveNonActivatingPanel(frame: panelFrame)
        let rootView = AmbientRailStripView(edge: .left, store: store)
            .ignoresSafeArea()
            .environment(\.colorScheme, .dark)
        let hostingView = PassThroughHostingView(rootView: rootView, edge: .left, store: store)
        hostingView.frame = NSRect(origin: .zero, size: panelFrame.size)
        hostingView.wantsLayer = true
        panel.contentView = hostingView
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }

        store.activateDrawer(podId: "notes", openedByEdge: true)
        try await Task.sleep(for: .milliseconds(250))

        // Cursor rests on the 4pt left rail bar (x = 2pt) at Clipboard's vertical band — never hovering any settled card (x >= 20pt).
        let railPoint = NSPoint(x: 2.0, y: panelFrame.height * (1.0 - 0.63))
        let rootForWalk = panel.contentView?.superview ?? hostingView
        store.activateDrawer(podId: "clipboard", openedByEdge: true)

        // Repeatedly simulate rail pointer movement + tracking-area updates + hover priming across the bezel slide-in window.
        for step in 0..<10 {
            try await Task.sleep(for: .milliseconds(16))
            forceUpdateAllTrackingAreas(in: hostingView)
            let pt = NSPoint(x: railPoint.x, y: railPoint.y + CGFloat(step % 3))
            hostingView.primeHoverTrackingIfNeeded(at: pt)
            try await dispatchInactiveHover(at: pt, in: panel, rootView: rootForWalk, sendEnter: true)

            let entered = collectSubviews(in: hostingView)
                .compactMap { $0 as? PurahActiveHoverNSView }
                .filter(\.isPointerInside)
            #expect(
                entered.isEmpty,
                "[step \(step)] Sliding Clipboard drawer must never trigger hover on a cursor sitting on the 4pt rail bar (x=2pt)"
            )
        }

        // Wait past the 120ms preview dwell timer and confirm no spurious preview appeared.
        try await Task.sleep(for: .milliseconds(200))
        #expect(
            ClipboardHoverPreviewController.shared.activeItemId == nil,
            "Moving from Notes to Clipboard along the rail bar must not pop up a hover preview (got \(String(describing: ClipboardHoverPreviewController.shared.activeItemId)))"
        )
        let spuriousPanel = findHoverPreviewPanel()
        #expect(
            spuriousPanel == nil || spuriousPanel?.isVisible == false,
            "Hover preview panel must remain hidden when cursor never left the rail bar"
        )

        // Positive control: once settled, intentionally hovering a card MUST still show the preview.
        let scrollView = try #require(
            collectSubviews(in: hostingView).compactMap { $0 as? NSScrollView }.first,
            "Expected NSScrollView inside settled ClipboardFullDrawerView"
        )
        let clipWinRect = scrollView.contentView.convert(scrollView.contentView.bounds, to: nil)
        let firstHoverView = try #require(
            collectSubviews(in: scrollView).compactMap { $0 as? PurahActiveHoverNSView }.first(where: {
                !$0.convert($0.bounds, to: nil).intersection(clipWinRect).isEmpty
            }),
            "Expected at least one visible Clipboard card hover view"
        )
        let settledCardRect = firstHoverView.convert(firstHoverView.bounds, to: nil).intersection(clipWinRect)
        let cardPoint = NSPoint(x: settledCardRect.midX, y: settledCardRect.midY)
        forceUpdateAllTrackingAreas(in: hostingView)
        hostingView.primeHoverTrackingIfNeeded(at: cardPoint)
        try await dispatchInactiveHover(at: cardPoint, in: panel, rootView: rootForWalk, sendEnter: true)
        try await Task.sleep(for: .milliseconds(250))

        #expect(
            ClipboardHoverPreviewController.shared.activeItemId != nil,
            "Positive control: intentionally hovering a settled Clipboard card after slide-in must still show preview"
        )
    }

    // MARK: - Bug 2 Regression Tests: Cross-Item Scoped Hide, Stepped Card Disappear, Post-Slide Stationary Hover

    @Test("Cross-item hide(forItemId: A) does not cancel or hide item B's pending or active preview")
    func testCrossItemHideDoesNotCancelOrHideNewItemPreview() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            let originalThemeId = ThemeManager.shared.activeThemePackId
            defer {
                ClipboardHoverPreviewController.shared.forceHide()
                ThemeManager.shared.selectThemePack(id: originalThemeId)
            }
            ThemeManager.shared.selectThemePack(id: "liquid-native")
            ClipboardHoverPreviewController.shared.forceHide()

            let itemA = ClipboardItem(id: "cross-race-a", type: .text("Stepped clipboard item A"))
            let itemB = ClipboardItem(id: "cross-race-b", type: .text("Stepped clipboard item B"))
            let palette = ThemeManager.shared.palette

            // Race 1: show(A) -> show(B) -> hide(forItemId: A) while B is still in its dwell window.
            ClipboardHoverPreviewController.shared.show(
                item: itemA,
                edge: .left,
                palette: palette,
                drawerWidth: 290,
                dwell: 0.06
            )
            ClipboardHoverPreviewController.shared.show(
                item: itemB,
                edge: .left,
                palette: palette,
                drawerWidth: 290,
                dwell: 0.06
            )
            ClipboardHoverPreviewController.shared.hide(forItemId: itemA.id)

            #expect(
                ClipboardHoverPreviewController.shared.pendingItemId == itemB.id,
                "hide(forItemId: A) must never cancel B's pending dwell"
            )

            try await Task.sleep(for: .milliseconds(160))
            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == itemB.id,
                "Item B preview must become active after dwell even when A fired hide(forItemId: A)"
            )
            let panelForB = try #require(
                findHoverPreviewPanel(),
                "Expected visible hover preview sidecar panel for item B"
            )
            #expect(panelForB.isVisible == true && panelForB.alphaValue > 0.9)
            #expect(panelForB.canHide == false, "Hover preview sidecar panel must set canHide = false")

            // Race 2: A's delayed .onDisappear fires AFTER B's preview is already visible.
            ClipboardHoverPreviewController.shared.hide(forItemId: itemA.id)
            try await Task.sleep(for: .milliseconds(220))
            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == itemB.id,
                "Stale hide(forItemId: A) after B is active must not hide B"
            )
            #expect(panelForB.isVisible == true && panelForB.alphaValue > 0.9)

            // Race 3: While B is visible, user briefly brushes A (pendingItemId = A) and exits A.
            ClipboardHoverPreviewController.shared.show(
                item: itemA,
                edge: .left,
                palette: palette,
                drawerWidth: 290,
                dwell: 0.12
            )
            ClipboardHoverPreviewController.shared.hide(forItemId: itemA.id)
            #expect(ClipboardHoverPreviewController.shared.pendingItemId == nil)
            try await Task.sleep(for: .milliseconds(220))
            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == itemB.id,
                "Cancelling A's pending dwell must not hide already-active item B"
            )
            #expect(panelForB.isVisible == true && panelForB.alphaValue > 0.9)

            // Control: hiding B itself still cleanly dismisses B.
            ClipboardHoverPreviewController.shared.hide(forItemId: itemB.id)
            try await Task.sleep(for: .milliseconds(220))
            #expect(ClipboardHoverPreviewController.shared.activeItemId == nil)
            #expect(panelForB.isVisible == false)
        }
    }

    @Test("ClipboardItemDrawerView.onDisappear uses item-scoped hide(forItemId:) instead of unscoped forceHide()")
    func testSteppedClipboardItemDrawerViewDisappearUsesItemScopedHide() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            let originalThemeId = ThemeManager.shared.activeThemePackId
            defer {
                ClipboardHoverPreviewController.shared.forceHide()
                ThemeManager.shared.selectThemePack(id: originalThemeId)
            }
            ThemeManager.shared.selectThemePack(id: "liquid-native")
            ClipboardHoverPreviewController.shared.forceHide()

            let suiteName = TestDefaults.uniqueName("stepped_card_scoped_hide")
            let defaults = TestDefaults.make(suiteName)
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let (clipService, cleanupClip) = SystemClipboardSyncService.createIsolatedTestService()
            defer { cleanupClip() }

            let itemA = ClipboardItem(id: "stepped-card-a", type: .text("Decomposed card A payload"))
            let itemB = ClipboardItem(id: "stepped-card-b", type: .text("Decomposed card B payload"))
            clipService.addItem(itemB)
            clipService.addItem(itemA)

            let store = PurahWorkspaceStore(userDefaults: defaults)
            let clipState = ClipboardPluginState(
                storage: ScopedPluginStorage(pluginId: "clipboard", defaults: defaults),
                service: clipService
            )
            clipState.isDecomposed = true
            clipState.items = [itemA, itemB]

            let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let panelFrame = NSRect(x: visibleRect.minX, y: visibleRect.minY + 120, width: 340, height: 140)
            let panel = makeInactiveNonActivatingPanel(frame: panelFrame)

            let cardAView = ClipboardItemDrawerView(
                item: itemA,
                subItemId: "clipboard-\(itemA.id)",
                edge: .left,
                state: .expandedDrawer,
                isPinned: false,
                height: 64,
                pluginState: clipState,
                store: store,
                onTogglePin: {}
            )
            let hosting = NSHostingView(rootView: AnyView(cardAView.environment(\.colorScheme, .dark)))
            hosting.frame = NSRect(origin: .zero, size: panelFrame.size)
            panel.contentView = hosting
            panel.orderFrontRegardless()
            defer {
                panel.orderOut(nil)
                panel.contentView = nil
            }
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))

            // Simulate user having switched to stepped card B and B's preview already being visible
            // while card A's exit transition finishes and triggers card A's .onDisappear.
            ClipboardHoverPreviewController.shared.show(
                item: itemB,
                edge: .left,
                palette: ThemeManager.shared.palette,
                drawerWidth: 290,
                dwell: 0.04
            )
            try await Task.sleep(for: .milliseconds(140))
            #expect(ClipboardHoverPreviewController.shared.activeItemId == itemB.id)

            // Unmount card A so its .onDisappear executes.
            hosting.rootView = AnyView(EmptyView())
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(220))

            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == itemB.id,
                "Card A's .onDisappear must not nuke Card B's active preview"
            )
            let previewPanel = findHoverPreviewPanel()
            #expect(
                previewPanel?.isVisible == true && (previewPanel?.alphaValue ?? 0) > 0.9,
                "Card B's hover preview sidecar must remain visible after Card A disappears"
            )

            // Control: mounting and unmounting Card B DOES dismiss Card B's own preview.
            let cardBView = ClipboardItemDrawerView(
                item: itemB,
                subItemId: "clipboard-\(itemB.id)",
                edge: .left,
                state: .expandedDrawer,
                isPinned: false,
                height: 64,
                pluginState: clipState,
                store: store,
                onTogglePin: {}
            )
            hosting.rootView = AnyView(cardBView.environment(\.colorScheme, .dark))
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))

            hosting.rootView = AnyView(EmptyView())
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(220))
            #expect(
                ClipboardHoverPreviewController.shared.activeItemId == nil,
                "Card B's .onDisappear must still hide Card B's own preview"
            )
        }
    }

    @Test("PurahActiveHoverNSView post-slide stationary hover recheck activates on settle and cancels on exit or pass-through")
    func testActiveHoverPostSlideStationaryRecheckAndCancellation() async throws {
        let visibleRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelFrame = NSRect(x: visibleRect.minX, y: visibleRect.minY + 180, width: 420, height: 180)
        let panel = makeInactiveNonActivatingPanel(frame: panelFrame)
        let container = NSView(frame: NSRect(origin: .zero, size: panelFrame.size))
        panel.contentView = container
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
        }

        // Case 1: Stationary pointer rests inside bounds while the card slides in from the left bezel.
        let hoverView = PurahActiveHoverNSView(frame: NSRect(x: -60, y: 40, width: 280, height: 64))
        var events: [Bool] = []
        hoverView.onHover = { events.append($0) }
        hoverView.windowMouseLocationProvider = { _ in NSPoint(x: 120, y: 72) }
        container.addSubview(hoverView)

        #expect(hoverView.hitTest(NSPoint(x: 50, y: 32)) == nil, "PurahActiveHoverNSView must preserve hitTest -> nil click-through")

        // First tracking update during slide-in (minX = -60 < -0.5 -> gate unsettled).
        hoverView.updateTrackingAreas()
        #expect(hoverView.isPointerInside == false)
        #expect(events.isEmpty, "Hover must stay suppressed while sliding out of the bezel")

        // Card settles at x = 16; user does NOT wiggle the mouse again.
        hoverView.frame = NSRect(x: 16, y: 40, width: 280, height: 64)
        try await Task.sleep(for: .milliseconds(200))

        #expect(hoverView.isPointerInside == true, "Stationary cursor inside bounds must activate hover once slide settles")
        #expect(events == [true], "Expected exactly one onHover(true) after post-slide recheck (got \(events))")

        // Case 2: mouseMoved while unsettled inside bounds must NOT falsely emit onHover(false).
        events.removeAll()
        hoverView.resetHoverState()
        #expect(events == [false])
        events.removeAll()

        hoverView.frame = NSRect(x: -40, y: 40, width: 280, height: 64)
        if let moveEvent = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: NSPoint(x: 120, y: 72),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 0,
            pressure: 0
        ) {
            hoverView.mouseMoved(with: moveEvent)
        }
        #expect(events.isEmpty, "Unsettled mouseMoved inside bounds must not falsely emit onHover(false)")
        hoverView.frame = NSRect(x: 16, y: 40, width: 280, height: 64)
        try await Task.sleep(for: .milliseconds(200))
        #expect(hoverView.isPointerInside == true && events == [true])

        // Case 3: Pointer moves outside bounds (e.g. stays on the 4pt rail bar) before settling -> recheck cancels cleanly.
        events.removeAll()
        hoverView.resetHoverState()
        events.removeAll()

        hoverView.frame = NSRect(x: -60, y: 40, width: 280, height: 64)
        hoverView.windowMouseLocationProvider = { _ in NSPoint(x: 120, y: 72) }
        hoverView.updateTrackingAreas()
        hoverView.frame = NSRect(x: 16, y: 40, width: 280, height: 64)
        hoverView.windowMouseLocationProvider = { _ in NSPoint(x: 2, y: 72) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(hoverView.isPointerInside == false && events.isEmpty, "Post-slide recheck must not fire when pointer left bounds")

        // Case 4: Window becomes click-through (ignoresMouseEvents = true) before settling -> recheck cancels cleanly.
        hoverView.frame = NSRect(x: -60, y: 40, width: 280, height: 64)
        hoverView.windowMouseLocationProvider = { _ in NSPoint(x: 120, y: 72) }
        hoverView.updateTrackingAreas()
        hoverView.frame = NSRect(x: 16, y: 40, width: 280, height: 64)
        panel.ignoresMouseEvents = true
        try await Task.sleep(for: .milliseconds(200))
        #expect(hoverView.isPointerInside == false && events.isEmpty, "Post-slide recheck must not fire when window is click-through")
    }
}
