// Tests/PurahCoreTests/HoverPreviewControllerTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI
@testable import PurahApp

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
    func testControllerTogglePinVisibilityAndFrame() throws {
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
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let shelfInsetFrame = store.activePreviewScreenFrame
        #expect(shelfInsetFrame != nil)
        if let shelfInsetFrame {
            let panelFrame = shelfInsetFrame.insetBy(dx: 28.0, dy: 20.0)
            #expect(panelFrame.width >= 260 && panelFrame.width <= 400)
            #expect(panelFrame.height >= 100 && panelFrame.height <= 460)
            #expect(visibleRect.contains(panelFrame))
        }
    }

    @Test("ClipboardHoverPreviewController show() displays visible panel after dwell and resists stale hide completion")
    func testControllerShowAfterDwellAndRapidRetrigger() async throws {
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

    private func makeInactiveNonActivatingPanel(frame: NSRect) -> NSPanel {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let panel = NSPanel(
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

    // MARK: - Sub-case A: Drop Shelf hover over icon/filename & row in inactive LSUIElement app

    @Test("Sub-case A: Drop Shelf hover over icon/filename (DraggableShelfItemNSView) & row body in inactive non-activating panel")
    func testDropShelfHoverPreviewInInactiveNonActivatingPanel() async throws {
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
        let iconFilenamePoint = NSPoint(x: dragWinRect.midX, y: dragWinRect.midY)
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
}
