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
}
