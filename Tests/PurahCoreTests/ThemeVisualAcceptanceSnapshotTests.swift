// Tests/PurahCoreTests/ThemeVisualAcceptanceSnapshotTests.swift
import Testing
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Theme Visual Acceptance & 2x Retina Gallery", .serialized)
@MainActor
struct ThemeVisualAcceptanceSnapshotTests {
    private static let retinaScale: CGFloat = 2.0

    private static var shouldCapture: Bool {
        ProcessInfo.processInfo.environment["PURAH_CAPTURE_SNAPSHOTS"] == "1"
    }

    private func outputDirectory() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/theme-acceptance", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func renderRetinaBitmap<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool,
        settleInterval: TimeInterval = 0.06
    ) throws -> NSBitmapImageRep {
        try autoreleasepool { () -> NSBitmapImageRep in
            let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
            let rootView = view
                .environment(\.colorScheme, isDark ? .dark : .light)
                .frame(width: size.width, height: size.height)

            let hosting = NSHostingView(rootView: rootView)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = appearance

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.appearance = appearance
            window.contentView = hosting
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            if settleInterval > 0 {
                RunLoop.main.run(until: Date().addingTimeInterval(settleInterval))
                hosting.layoutSubtreeIfNeeded()
            }

            let pixelW = Int((size.width * Self.retinaScale).rounded())
            let pixelH = Int((size.height * Self.retinaScale).rounded())
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                window.orderOut(nil)
                window.contentView = nil
                throw NSError(domain: "ThemeAcceptance", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to allocate 2x Retina NSBitmapImageRep"
                ])
            }
            rep.size = size

            appearance.performAsCurrentDrawingAppearance {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
            }
            window.orderOut(nil)
            window.contentView = nil
            return rep
        }
    }

    @discardableResult
    private func renderRetinaPNG<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool,
        to url: URL
    ) async throws -> (pixelsWide: Int, pixelsHigh: Int, byteCount: Int) {
        let result = try autoreleasepool { () -> (pixelsWide: Int, pixelsHigh: Int, byteCount: Int) in
            let rep = try renderRetinaBitmap(view, size: size, isDark: isDark)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "ThemeAcceptance", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to encode PNG for \(url.lastPathComponent)"
                ])
            }
            try png.write(to: url, options: .atomic)
            return (rep.pixelsWide, rep.pixelsHigh, png.count)
        }
        await Task.yield()
        return result
    }

    // MARK: - Simulated Desktop Wallpaper Backdrop

    @ViewBuilder
    private func simulatedDesktopBackdrop(isDark: Bool) -> some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: isDark
                        ? [
                            Color(hex: "#0D1528"),
                            Color(hex: "#192647"),
                            Color(hex: "#271F48"),
                            Color(hex: "#13293D")
                        ]
                        : [
                            Color(hex: "#BFD9F2"),
                            Color(hex: "#E6D5EB"),
                            Color(hex: "#F6DFC9"),
                            Color(hex: "#CCE4DC")
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                ZStack {
                    // Vivid chromatic blobs that softly breathe through frosted materials
                    Circle()
                        .fill(Color(hex: isDark ? "#00B4D8" : "#4EA8DE").opacity(isDark ? 0.34 : 0.42))
                        .frame(width: 420, height: 420)
                        .blur(radius: 75)
                        .offset(x: -140, y: -110)

                    Circle()
                        .fill(Color(hex: isDark ? "#D97706" : "#F59E0B").opacity(isDark ? 0.28 : 0.35))
                        .frame(width: 360, height: 360)
                        .blur(radius: 70)
                        .offset(x: 140, y: 100)

                    Circle()
                        .fill(Color(hex: isDark ? "#7C3AED" : "#A78BFA").opacity(isDark ? 0.28 : 0.30))
                        .frame(width: 320, height: 320)
                        .blur(radius: 65)
                        .offset(x: 20, y: -50)

                    // Subtle code-window lines behind translucent frosted glass
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<14, id: \.self) { row in
                            HStack(spacing: 10) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.primary.opacity(isDark ? 0.14 : 0.12))
                                    .frame(width: CGFloat(60 + (row * 29) % 90), height: 6)
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color(hex: row % 3 == 0 ? "#38BDF8" : "#F59E0B").opacity(isDark ? 0.25 : 0.32))
                                    .frame(width: CGFloat(90 + (row * 47) % 140), height: 6)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(24)
                }
            }
            .clipped()
    }

    // MARK: - Single Theme Composite Drawer Showcase Specimen

    @ViewBuilder
    private func themeDrawerSpecimen(
        pack: PurahThemePack,
        isDark: Bool
    ) -> some View {
        let scheme: ColorScheme = isDark ? .dark : .light
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: scheme)
        let accent = tokens.primaryAccent
        let accentInk = accent.adaptiveInk(for: scheme)
        let drawerShape = PurahDrawerShape.composite(
            edge: .right,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )

        VStack(alignment: .leading, spacing: 10) {
            // Theme Title Banner
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.name)
                        .font(tokens.displayFont(size: 13.5, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(isDark ? .white : Color.slateInk)
                    Text("\(pack.physics.backdropMode.rawValue) · \(pack.physics.grainKind.rawValue) · \(pack.physics.railFinish.rawValue)")
                        .font(tokens.monoFont(size: 8.5, weight: .medium))
                        .foregroundColor((isDark ? Color.white : Color.slateInk).opacity(0.74))
                }
                Spacer()
            }

            HStack(spacing: 8) {
                // Live 8pt rail bar specimen beside drawer
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(accent.opacity(0.88))
                    .overlay(
                        PurahRailFinishOverlay(
                            tokens: tokens,
                            barWidth: 8,
                            cornerRadius: 4,
                            tintColor: accent
                        )
                    )
                    .frame(width: 8, height: 320)

                // Full Drawer Card
                VStack(alignment: .leading, spacing: 10) {
                    // Header + Host Header Tools
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(accentInk)
                        Text(pack.id == "sheikah-slate" ? "RUNE WORKBENCH" : "WORKSPACE POD")
                            .font(tokens.displayFont(size: 11.5, weight: .bold))
                            .tracking(tokens.titleTracking)
                            .foregroundColor(tokens.hudPrimaryInk)
                            .textCase(tokens.uppercaseSectionLabels ? .uppercase : nil)

                        PurahHeaderBadge("PRO", tint: accent)

                        Spacer(minLength: 4)

                        PurahDrawerHeaderTools(
                            onSettings: {},
                            settingsHelp: "Settings",
                            isPinned: true,
                            tintColor: accent,
                            onTogglePin: {}
                        )
                    }

                    // Recessed Search Well (Sunken Polarity)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(accentInk)
                        Text("Search clips, runes, commands...")
                            .font(tokens.bodyFont(size: 10.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                        Spacer()
                        Text("⌘F")
                            .font(tokens.monoFont(size: 9, weight: .semibold))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .purahRecessedWell(
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        isFocused: false,
                        accentColor: accent
                    )

                    // Elevated Item Cards (Raised Polarity)
                    VStack(spacing: 6) {
                        sampleItemCardRow(
                            tokens: tokens,
                            accent: Color(hex: pack.resolvedVariant(forDark: isDark).podPalette["vitals"] ?? pack.resolvedVariant(forDark: isDark).primaryAccentHex),
                            icon: "cpu",
                            title: "Apple Silicon Telemetry",
                            subtitle: "M4 Max · 38°C · 12.4 GB/s",
                            badge: "LIVE",
                            isHovered: true
                        )

                        sampleItemCardRow(
                            tokens: tokens,
                            accent: Color(hex: pack.resolvedVariant(forDark: isDark).podPalette["notes"] ?? pack.resolvedVariant(forDark: isDark).primaryAccentHex),
                            icon: "note.text",
                            title: "Tactile Material Spec",
                            subtitle: "Grain & 135° Catchlight Lip",
                            badge: "MD",
                            isHovered: false
                        )
                    }

                    Spacer(minLength: 2)

                    // Bottom Tactile Action Keycaps
                    HStack(spacing: 8) {
                        Button {} label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9, weight: .bold))
                                Text("Run Script")
                                    .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                            }
                            .foregroundColor(tokens.hudPrimaryInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                        }
                        .buttonStyle(TactileKeycapButtonStyle())

                        Button {} label: {
                            HStack(spacing: 4) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9, weight: .bold))
                                Text("Pin Drawer")
                                    .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                            }
                            .foregroundColor(accentInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                        }
                        .buttonStyle(TactileKeycapButtonStyle(
                            fillColor: accent.opacity(isDark ? 0.22 : 0.14),
                            borderColor: accent.opacity(0.45)
                        ))

                        Spacer()
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, CGFloat(min(max(tokens.geometry.drawerPadding, 10), 14)))
                .frame(width: 304, height: 320, alignment: .topLeading)
                .liquidDrawerBackground(shape: drawerShape, accentColor: accent)
            }
        }
        .fontDesign(tokens.fontDesign)
        .tint(accent)
    }

    @ViewBuilder
    private func sampleItemCardRow(
        tokens: PurahSurfaceTokens,
        accent: Color,
        icon: String,
        title: String,
        subtitle: String,
        badge: String,
        isHovered: Bool
    ) -> some View {
        let effectiveInk = accent.adaptiveInk(for: tokens.colorScheme)
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .fill(effectiveInk.opacity(tokens.isDark ? 0.18 : 0.12))
                .frame(width: 26, height: 26)
                .overlay(
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(effectiveInk)
                )

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(tokens.displayFont(size: 11, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    Text(badge)
                        .font(tokens.monoFont(size: 8, weight: .bold))
                        .foregroundColor(effectiveInk)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(effectiveInk.opacity(0.14)))
                }
                Text(subtitle)
                    .font(tokens.monoFont(size: 9.5, weight: .regular))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .purahItemCard(accent: accent, isHovered: isHovered, isActive: isHovered)
    }

    // MARK: - Gallery Composites

    @ViewBuilder
    private func railFinishesMacroView() -> some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: "#12151C"), Color(hex: "#1C212C")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 18) {
                Text("PURAH 8PT EDGE RAIL FINISHES (ALL 5 THEMES) — 4X MACRO COMPARISON")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundColor(.white.opacity(0.92))

                HStack(spacing: 28) {
                    ForEach(BuiltInThemePacks.all) { pack in
                        let finish = pack.physics.railFinish
                        let accent = Color(hex: pack.resolvedVariant(forDark: true).primaryAccentHex)
                        VStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.black.opacity(0.32))
                                    .frame(width: 92, height: 280)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                                    )

                                // Zoom 8pt physical bar cleanly by 4x -> 32x240 visual macro
                                HStack(spacing: 14) {
                                    let railTokens = PurahSurfaceTokens(themePack: pack, colorScheme: .dark)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(accent.opacity(0.90))
                                        .overlay(
                                            PurahRailFinishOverlay(
                                                tokens: railTokens,
                                                barWidth: 8,
                                                cornerRadius: 4,
                                                tintColor: accent
                                            )
                                        )
                                        .frame(width: 8, height: 60)
                                        .scaleEffect(3.8)
                                }
                            }

                            VStack(spacing: 3) {
                                Text(pack.name)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundColor(.white)
                                Text(finish.rawValue)
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundColor(accent)
                            }
                        }
                    }
                }
            }
            .padding(28)
        }
    }

    @ViewBuilder
    private func elevationPolarityColumn(pack: PurahThemePack) -> some View {
        let isDark = pack.id != "daylight-paper"
        let scheme: ColorScheme = isDark ? .dark : .light
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: scheme)
        let accent = tokens.primaryAccent

        ZStack {
            simulatedDesktopBackdrop(isDark: isDark)

            VStack(alignment: .leading, spacing: 12) {
                Text("\(pack.name) (\(isDark ? "Dark" : "Light"))")
                    .font(tokens.displayFont(size: 12, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)

                // Elevated card + keycap specimen
                VStack(alignment: .leading, spacing: 8) {
                    Text("ELEVATED (+Z)")
                        .font(tokens.monoFont(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)

                    HStack {
                        Text("Raised Card Catchlight")
                            .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Spacer()
                        Text("⌘⏎")
                            .font(tokens.monoFont(size: 9.5, weight: .bold))
                            .foregroundColor(accent.adaptiveInk(for: scheme))
                    }
                    .padding(9)
                    .liquidCardBackground(strokeColor: accent)

                    HStack(spacing: 8) {
                        Button {} label: {
                            Text("Elevated Keycap")
                                .font(tokens.bodyFont(size: 10, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(TactileKeycapButtonStyle())
                        Spacer()
                    }
                }

                Divider().background(tokens.hairlineBorder)

                // Recessed well specimen
                VStack(alignment: .leading, spacing: 6) {
                    Text("RECESSED (-Z)")
                        .font(tokens.monoFont(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(accent.adaptiveInk(for: scheme))
                        Text("Sunken Search Well")
                            .font(tokens.bodyFont(size: 10.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .purahRecessedWell(
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        isFocused: false,
                        accentColor: accent
                    )
                }
            }
            .padding(14)
            .frame(width: 245)
            .liquidDrawerBackground(
                shape: PurahDrawerShape.composite(
                    edge: .right,
                    radius: CGFloat(tokens.geometry.drawerOuterRadius)
                ),
                accentColor: accent
            )
            .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .environment(\.colorScheme, scheme)
    }

    private func renderElevationPolarityCloseup(size: CGSize, to url: URL) async throws {
        let theme = ThemeManager.shared
        let colSize = CGSize(width: 256, height: 268)
        var columnImages: [NSImage] = []
        for pack in BuiltInThemePacks.all {
            theme.selectThemePack(id: pack.id)
            let isDark = pack.id != "daylight-paper"
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-polarity-\(pack.id)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try await renderRetinaPNG(
                elevationPolarityColumn(pack: pack),
                size: colSize,
                isDark: isDark,
                to: tempURL
            )
            if let img = NSImage(contentsOf: tempURL) {
                columnImages.append(img)
            }
        }

        let composed = ZStack {
            LinearGradient(
                colors: [Color(hex: "#161B22"), Color(hex: "#202631")],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 14) {
                Text("SURFACE ELEVATION POLARITY — ELEVATED CATCHLIGHT VS RECESSED WELL")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .tracking(0.9)
                    .foregroundColor(.white.opacity(0.92))

                HStack(spacing: 12) {
                    ForEach(Array(columnImages.enumerated()), id: \.offset) { _, image in
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: colSize.width, height: colSize.height)
                    }
                }
            }
            .padding(22)
        }
        try await renderRetinaPNG(composed, size: size, isDark: true, to: url)
    }

    // MARK: - Markdown Option C & Solid Button Contrast Specimen

    private static let optionCSampleMarkdown: String = """
    Conform to `PurahPodPlugin` and `ThemePalette` for Option C pills.

    1. Sheikah PluginSDK Root: `/Applications/Sheikah.app/Contents/Resources/PluginSDK`
     (Fallback if moved: run `mdfind "kMDItemCFBundleIdentifier == 'com.sheikah.native'"` to locate it in Spotlight.)
    """

    @ViewBuilder
    private func markdownOptionCAndCopyPillColumn(pack: PurahThemePack) -> some View {
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: .dark)
        let accent = tokens.primaryAccent
        let typography = NotesEditorTypography.resolve(
            tokens: tokens,
            overrideFontFamily: nil,
            bodySize: 11.5
        )
        let translateBlue = Color(hex: "#5BA8FF")
        let systemBlue = Color(hex: "#007AFF")
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let drawerShape = PurahDrawerShape.composite(
            edge: .right,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accent)
                Text("\(pack.name) · Dark")
                    .font(tokens.displayFont(size: 12, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudPrimaryInk)
                Spacer()
                PurahHeaderBadge("OPTION C", tint: accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("INTERACTIVE MARKDOWN PREVIEW (SWIFTUI TEXTRENDERER)")
                    .font(tokens.monoFont(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)

                InteractiveMarkdownPreviewView(
                    markdown: Self.optionCSampleMarkdown,
                    fontSize: 11.5,
                    accentColor: accent,
                    onToggleChecklist: { _ in }
                )
                .frame(height: 152)
                .padding(6)
                .purahRecessedWell(
                    cornerRadius: controlRadius,
                    isFocused: false,
                    accentColor: accent,
                    themePack: pack
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("PURAH NOTES NSTEXTVIEW (APPKIT TEXTSTORAGE)")
                    .font(tokens.monoFont(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)

                NotesMarkdownEditorView(
                    text: Self.optionCSampleMarkdown,
                    accentColor: accent,
                    onTextChange: { _ in },
                    typography: typography
                )
                .frame(height: 152)
                .padding(4)
                .purahRecessedWell(
                    cornerRadius: controlRadius,
                    isFocused: true,
                    accentColor: accent,
                    themePack: pack
                )
            }

            // Fixed high-contrast solid-fill action pills
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 8.5, weight: .bold))
                    Text("Copy Result ↵")
                        .font(tokens.displayFont(size: 9.5, weight: .bold))
                        .tracking(tokens.titleTracking)
                }
                .foregroundColor(translateBlue.contrastingSolidInk)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(translateBlue)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )

                HStack(spacing: 3) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 8.5, weight: .bold))
                    Text("Send Refinement")
                        .font(tokens.displayFont(size: 9, weight: .bold))
                        .tracking(tokens.titleTracking)
                }
                .foregroundColor(systemBlue.contrastingSolidInk)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(systemBlue)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )

                Text("Allow")
                    .font(tokens.bodyFont(size: 9, weight: .bold))
                    .foregroundColor(tokens.successAccent.contrastingSolidInk)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.successAccent)
                    )

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .frame(width: 430, alignment: .topLeading)
        .liquidDrawerBackground(shape: drawerShape, accentColor: accent)
        .environment(\.colorScheme, .dark)
    }

    private func renderMarkdownOptionCAndCopyPill(size: CGSize, to url: URL) async throws {
        let theme = ThemeManager.shared
        let targetPacks = [BuiltInThemePacks.daylightPaper, BuiltInThemePacks.sheikahSlate]
        let colSize = CGSize(width: 454, height: 472)
        var columnImages: [NSImage] = []

        for pack in targetPacks {
            theme.selectThemePack(id: pack.id)
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-md-\(pack.id)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let wrapped = ZStack {
                simulatedDesktopBackdrop(isDark: true)
                markdownOptionCAndCopyPillColumn(pack: pack)
                    .padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            try await renderRetinaPNG(wrapped, size: colSize, isDark: true, to: tempURL)
            if let img = NSImage(contentsOf: tempURL) {
                columnImages.append(img)
            }
        }

        let composed = ZStack {
            LinearGradient(
                colors: [Color(hex: "#0D1528"), Color(hex: "#192647")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(alignment: .leading, spacing: 12) {
                Text("MARKDOWN OPTION C (SHORT 4PT CAPSULES + WRAPPED COMMANDS) & SOLID INK CONTRAST")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(.white.opacity(0.92))

                HStack(spacing: 16) {
                    ForEach(Array(columnImages.enumerated()), id: \.offset) { _, image in
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: colSize.width, height: colSize.height)
                    }
                }
            }
            .padding(18)
        }
        try await renderRetinaPNG(composed, size: size, isDark: true, to: url)
    }

    // MARK: - Real Tight-Margin Clipboard Drawer Specimen (Tactile Studio Dark & Light)

    private func synthesizeSamplePNG(at url: URL, width: Int = 92, height: Int = 92) throws {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "ThemeAcceptance", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Failed to allocate sample PNG bitmap"
            ])
        }
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x) / Double(max(width - 1, 1))
                let fy = Double(y) / Double(max(height - 1, 1))
                let r = Int((0.18 + 0.72 * fx) * 255.0)
                let g = Int((0.35 + 0.45 * (1.0 - fy)) * 255.0)
                let b = Int((0.65 + 0.30 * fy) * 255.0)
                let color = NSColor(
                    calibratedRed: CGFloat(r) / 255.0,
                    green: CGFloat(g) / 255.0,
                    blue: CGFloat(b) / 255.0,
                    alpha: 1.0
                )
                rep.setColor(color, atX: x, y: y)
            }
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ThemeAcceptance", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Failed to encode sample PNG"
            ])
        }
        try png.write(to: url, options: .atomic)
    }

    private func makeIsolatedClipboardDrawer(
        pack: PurahThemePack,
        isDark: Bool,
        items: [ClipboardItem],
        defaults: UserDefaults,
        service: SystemClipboardSyncService
    ) -> some View {
        let scheme: ColorScheme = isDark ? .dark : .light
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: scheme)
        let accent = Color(hex: pack.resolvedVariant(forDark: isDark).podPalette["clipboard"] ?? "#2DD4BF")
        let storage = ScopedPluginStorage(pluginId: "clipboard_acceptance_\(isDark ? "dark" : "light")", defaults: defaults)
        let state = ClipboardPluginState(storage: storage, service: service)
        state.items = items

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let pod = SlotPod(
            id: "clipboard",
            name: "Clipboard",
            systemIcon: "doc.on.clipboard.fill",
            edge: .right,
            range: NormalizedRange(start: 0.2, length: 0.5),
            ambientStyle: .progressTimeline,
            preferredZone: .goldenAction,
            ergonomicWeight: 30.0
        )
        let palette = ThemePalette.palette(themePack: pack)
        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 460,
            drawerWidth: 380,
            isExpanded: true,
            isPinned: true,
            accentColor: accent,
            palette: palette,
            storage: storage,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
        let shape = PurahDrawerShape.composite(
            edge: .right,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )
        return ClipboardFullDrawerView(state: state, context: context)
            .frame(width: 380, height: 460)
            .liquidDrawerBackground(shape: shape, accentColor: accent)
            .environment(\.colorScheme, scheme)
            .fontDesign(tokens.fontDesign)
            .tint(accent)
    }

    private func renderClipboardDrawerHalfBitmaps() async throws -> [(label: String, rep: NSBitmapImageRep)] {
        let pack = BuiltInThemePacks.tactileStudio
        let defaults = TestDefaults.make(TestDefaults.uniqueName("acceptance_clipboard_tactile"))
        let (service, cleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanup() }

        let sampleImgURL = service.storageDirectory.appendingPathComponent("images/sample-swatch.png")
        try FileManager.default.createDirectory(
            at: sampleImgURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try synthesizeSamplePNG(at: sampleImgURL)
        let sampleImgBytes = (try? Data(contentsOf: sampleImgURL).count) ?? 4096

        let items: [ClipboardItem] = [
            ClipboardItem(
                id: "clip-star-code",
                type: .text("Conform to PurahPodPlugin & PurahSurfaceTokens for zero-clip tactile surfaces.\nlet radius = tokens.geometry.cardRadius"),
                isFavorite: true
            ),
            ClipboardItem(
                id: "clip-star-color",
                type: .color(hex: "#FF6B35", red: 1.0, green: 0.42, blue: 0.208, alpha: 1.0),
                isFavorite: true
            ),
            ClipboardItem(
                id: "clip-image",
                type: .image(
                    filePath: sampleImgURL.path,
                    thumbnailPath: sampleImgURL.path,
                    pixelWidth: 92,
                    pixelHeight: 92,
                    byteSize: sampleImgBytes
                ),
                isFavorite: false
            ),
            ClipboardItem(
                id: "clip-text-cmd",
                type: .text("swift test --disable-sandbox --filter ThemeVisualAcceptanceSnapshotTests"),
                isFavorite: false
            )
        ]

        let halfSize = CGSize(width: 398, height: 500)
        var bitmaps: [(String, NSBitmapImageRep)] = []
        for isDark in [true, false] {
            let halfView = ZStack {
                simulatedDesktopBackdrop(isDark: isDark)
                makeIsolatedClipboardDrawer(
                    pack: pack,
                    isDark: isDark,
                    items: items,
                    defaults: defaults,
                    service: service
                )
            }
            let rep = try renderRetinaBitmap(halfView, size: halfSize, isDark: isDark, settleInterval: 0.025)
            bitmaps.append((isDark ? "Dark" : "Light", rep))
            await Task.yield()
        }
        try #require(bitmaps.count == 2)
        return bitmaps
    }

    private func renderRealClipboardDrawerTactileStudio(size: CGSize, to url: URL) async throws {
        let bitmaps = try await renderClipboardDrawerHalfBitmaps()
        let halfSize = CGSize(width: 398, height: 500)
        let halfImages: [NSImage] = bitmaps.map { _, rep in
            let img = NSImage(size: halfSize)
            img.addRepresentation(rep)
            return img
        }
        try #require(halfImages.count == 2)

        let board = HStack(spacing: 0) {
            Image(nsImage: halfImages[0])
                .resizable()
                .interpolation(.high)
                .frame(width: halfSize.width, height: halfSize.height)
            Image(nsImage: halfImages[1])
                .resizable()
                .interpolation(.high)
                .frame(width: halfSize.width, height: halfSize.height)
        }

        try await renderRetinaPNG(board, size: size, isDark: true, to: url)
    }

    private func assertNoShadowCutoffStepInClipboardDrawer(
        label: String,
        rep: NSBitmapImageRep,
        originX: Int = 18
    ) {
        // Each 398x500 half centers a 380x460 drawer -> x_pt 9..389 (x_px 18..778) and x_pt 407..787 (x_px 814..1574),
        // y_pt 20..480 (y_px 40..960). Inside each drawer, cards sit at x_rel_pt = 8pt (dx = 16 px).
        // Check the outer scroll-clip margin zone (dx = 2..5 px, i.e., 1pt..2.5pt inside drawer)
        // across the vertical card region (y_px 68..420) for any abrupt vertical cutoff step,
        // and check top horizontal margin (dy = 2..5 px, i.e., y_px 42..45) across x_rel_pt = 12..368pt.
        var maxVerticalGutterStep = 0.0
        for y in 68..<420 {
            for dx in 2..<6 {
                guard let c0 = rep.colorAt(x: originX + dx, y: y)?.usingColorSpace(.deviceRGB),
                      let c1 = rep.colorAt(x: originX + dx + 1, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                let dR = abs(c0.redComponent - c1.redComponent) * 255.0
                let dG = abs(c0.greenComponent - c1.greenComponent) * 255.0
                let dB = abs(c0.blueComponent - c1.blueComponent) * 255.0
                maxVerticalGutterStep = max(maxVerticalGutterStep, max(dR, max(dG, dB)))
            }
        }
        #expect(
            maxVerticalGutterStep <= 5.5,
            "\(label) Clipboard drawer showed vertical shadow cutoff step in outer gutter: ΔRGB=\(maxVerticalGutterStep)"
        )

        var maxHorizontalTopStep = 0.0
        let topOriginY = 40
        for x in (originX + 24)..<(originX + 736) {
            for dy in 2..<6 {
                guard let c0 = rep.colorAt(x: x, y: topOriginY + dy)?.usingColorSpace(.deviceRGB),
                      let c1 = rep.colorAt(x: x, y: topOriginY + dy + 1)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                let dR = abs(c0.redComponent - c1.redComponent) * 255.0
                let dG = abs(c0.greenComponent - c1.greenComponent) * 255.0
                let dB = abs(c0.blueComponent - c1.blueComponent) * 255.0
                maxHorizontalTopStep = max(maxHorizontalTopStep, max(dR, max(dG, dB)))
            }
        }
        #expect(
            maxHorizontalTopStep <= 5.5,
            "\(label) Clipboard drawer showed horizontal shadow cutoff step in top gutter: ΔRGB=\(maxHorizontalTopStep)"
        )
    }

    private func assertNoShadowCutoffStepInClipboardDrawer(pngURL: URL) throws {
        let data = try Data(contentsOf: pngURL)
        let rep = try #require(NSBitmapImageRep(data: data))
        let drawerOffsetsPx = [("Dark", 18), ("Light", 814)]
        for (label, originX) in drawerOffsetsPx {
            assertNoShadowCutoffStepInClipboardDrawer(label: label, rep: rep, originX: originX)
        }
    }

    // MARK: - Verification & PNG Generation Test

    @Test("Material TextureCache synthesizes seamless 128x128 tiles, verifies Retina pixel metrics, and exports 16-file gallery when PURAH_CAPTURE_SNAPSHOTS=1")
    func testMaterialTexturesAndGenerateRetinaAcceptanceGallery() async throws {
        // 1. Assert Material Texture Cache deterministically synthesizes 128x128 tiles
        for dark in [false, true] {
            #expect(PurahMaterialTextureCache.shared.tileImage(for: PurahNoiseGeneratorKind.none, isDark: dark) == nil)
            #expect(PurahMaterialTextureCache.shared.tileImage(for: PurahThemeGrainKind.none, isDark: dark) == nil)
            for generator in [PurahNoiseGeneratorKind.anisotropicLinear, .organicFiber, .cellularEtch, .uniformGaussian] {
                let tileA = try #require(PurahMaterialTextureCache.shared.tileImage(for: generator, isDark: dark))
                let tileB = try #require(PurahMaterialTextureCache.shared.tileImage(for: generator, isDark: dark))
                #expect(tileA.width == 128)
                #expect(tileA.height == 128)
                #expect(tileA === tileB)
            }
            for kind in [PurahThemeGrainKind.anodizedMetal, .cottonPaper, .etchedSlate, .ceramicMatte] {
                let tileA = try #require(PurahMaterialTextureCache.shared.tileImage(for: kind, isDark: dark))
                let tileB = try #require(PurahMaterialTextureCache.shared.tileImage(for: kind, isDark: dark))
                #expect(tileA.width == 128)
                #expect(tileA.height == 128)
                #expect(tileA === tileB)
            }
        }

        let theme = ThemeManager.shared
        let originalId = theme.activeThemePackId
        let originalMono = theme.forceMonochromePods
        let marketFixturePacks = [
            BuiltInThemePacks.obsidianMono,
            BuiltInThemePacks.daylightPaper,
            BuiltInThemePacks.tactileStudio
        ]
        var importedFixtureIDs: [String] = []
        for fixture in marketFixturePacks where theme.packStore.rawPack(for: fixture.id) == nil {
            let encoded = try JSONEncoder().encode(fixture)
            _ = try theme.importThemePack(from: encoded)
            importedFixtureIDs.append(fixture.id)
        }
        defer {
            theme.resetOverrides(for: "tactile-studio")
            theme.forceMonochromePods = originalMono
            theme.selectThemePack(id: originalId)
            for id in importedFixtureIDs {
                try? theme.deleteImportedThemePack(id: id)
            }
        }
        theme.forceMonochromePods = false

        // 2. Heavy 16-file disk gallery PNG export is gated behind PURAH_CAPTURE_SNAPSHOTS=1
        //    so parallel `swift test` never starves millisecond-sensitive suites on @MainActor.
        //    When unset, we still run a representative lightweight 2x Retina PNG render and
        //    execute all deterministic pixel-level shadow-gutter, grain ΔRGB, and appearance checks.
        if Self.shouldCapture {
            // Clean out stale PNGs in .build/theme-acceptance (preserve pi-ux-review.md and non-PNGs)
            let dir = try outputDirectory()
            if let existing = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for fileURL in existing where fileURL.pathExtension.lowercased() == "png" {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }

            var generated: [(String, CGSize)] = []

            // 01 & 02: Side-by-side all 5 themes in Dark and Light modes (~1780pt wide)
            let boardSize = CGSize(width: 1780, height: 424)
            try await renderPNGForAllFiveThemes(isDark: true, size: boardSize, to: dir.appendingPathComponent("01-five-themes-drawers-dark.png"))
            generated.append(("01-five-themes-drawers-dark.png", boardSize))

            try await renderPNGForAllFiveThemes(isDark: false, size: boardSize, to: dir.appendingPathComponent("02-five-themes-drawers-light.png"))
            generated.append(("02-five-themes-drawers-light.png", boardSize))

            // 03: Macro 4x Rail Finishes Comparison (all 5 finishes)
            let railSize = CGSize(width: 780, height: 410)
            try await renderRetinaPNG(
                railFinishesMacroView(),
                size: railSize,
                isDark: true,
                to: dir.appendingPathComponent("03-rail-finishes-macro.png")
            )
            generated.append(("03-rail-finishes-macro.png", railSize))

            // 04: Elevation Polarity Close-Up (all 5 themes)
            let polaritySize = CGSize(width: 1372, height: 344)
            try await renderElevationPolarityCloseup(
                size: polaritySize,
                to: dir.appendingPathComponent("04-elevation-polarity-closeup.png")
            )
            generated.append(("04-elevation-polarity-closeup.png", polaritySize))

            // 05: General Settings Appearance Section (2-column mini-stage selector + expanded tick-free fine-tune)
            theme.selectThemePack(id: "tactile-studio")
            theme.setOverride(0.62, for: .grainIntensity, themeId: "tactile-studio")
            let isolatedDefaults = TestDefaults.make(TestDefaults.uniqueName("acceptance_general_ui"))
            let isolatedStore = PurahWorkspaceStore(userDefaults: isolatedDefaults)
            let generalView = GeneralSettingsView(
                store: isolatedStore,
                onBrowseThemesInMarket: {},
                initialTactilityExpanded: true,
                previewAppearanceCardOnly: true
            )
            let generalSize = CGSize(width: 680, height: 960)
            try await renderRetinaPNG(
                ZStack {
                    Color(hex: "#16181D")
                    generalView
                        .padding(24)
                },
                size: generalSize,
                isDark: true,
                to: dir.appendingPathComponent("05-general-theme-selector-and-finetune.png")
            )
            generated.append(("05-general-theme-selector-and-finetune.png", generalSize))

            // 06: Markdown Option C (InteractiveMarkdownPreviewView + PurahNotesNSTextView) + Fixed Blue Copy Pill
            let markdownSize = CGSize(width: 960, height: 540)
            try await renderMarkdownOptionCAndCopyPill(
                size: markdownSize,
                to: dir.appendingPathComponent("06-markdown-option-c-and-copy-pill.png")
            )
            generated.append(("06-markdown-option-c-and-copy-pill.png", markdownSize))

            // 07: Real Tight-Margin Clipboard Drawer in Tactile Studio Dark & Light (380x460 each, 796x500 board)
            theme.resetOverrides(for: "tactile-studio")
            theme.selectThemePack(id: "tactile-studio")
            let clipboardBoardSize = CGSize(width: 796, height: 500)
            let clipboardPngURL = dir.appendingPathComponent("07-real-clipboard-drawer-tactile-studio.png")
            try await renderRealClipboardDrawerTactileStudio(
                size: clipboardBoardSize,
                to: clipboardPngURL
            )
            generated.append(("07-real-clipboard-drawer-tactile-studio.png", clipboardBoardSize))

            // 08: Calendar & Composite Gutters in Tactile Studio Dark & Light
            theme.resetOverrides(for: "tactile-studio")
            theme.selectThemePack(id: "tactile-studio")
            let calTodoBoardSize = CGSize(width: 1470, height: 520)
            let calTodoPngURL = dir.appendingPathComponent("08-calendar-and-composite-gutters-tactile-studio.png")
            let calendarSpecimens = try await renderCalendarAndTodoCompositeGutters(
                size: calTodoBoardSize,
                to: calTodoPngURL
            )
            generated.append(("08-calendar-and-composite-gutters-tactile-studio.png", calTodoBoardSize))

            // 09 & 10: All 6 Decomposed Pods (Compact 1-Row & 110pt Stretched) across 4 Themes (Dark & Light)
            let steppedBoardSize = CGSize(width: 1690, height: 1180)
            try await renderSixDecomposedSteppedPods(
                isDark: true,
                size: steppedBoardSize,
                to: dir.appendingPathComponent("09-decomposed-stepped-chips-six-pods-dark.png")
            )
            generated.append(("09-decomposed-stepped-chips-six-pods-dark.png", steppedBoardSize))

            try await renderSixDecomposedSteppedPods(
                isDark: false,
                size: steppedBoardSize,
                to: dir.appendingPathComponent("10-decomposed-stepped-chips-six-pods-light.png")
            )
            generated.append(("10-decomposed-stepped-chips-six-pods-light.png", steppedBoardSize))

            // 11: +N More Merged Overview Drawers (Tactile Studio Dark & Sheikah Slate Dark)
            let overviewsBoardSize = CGSize(width: 1200, height: 920)
            let overviewsPngURL = dir.appendingPathComponent("11-decomposed-plus-n-more-overviews.png")
            try await renderDecomposedPlusNMoreOverviews(
                size: overviewsBoardSize,
                to: overviewsPngURL
            )
            generated.append(("11-decomposed-plus-n-more-overviews.png", overviewsBoardSize))

            // theme-*.png: Individual High-Res Theme Showcase Cards (Dark + Light side by side per built-in pack)
            let showcaseSize = CGSize(width: 716, height: 420)
            for pack in BuiltInThemePacks.all {
                theme.selectThemePack(id: pack.id)
                let fileName = "theme-\(pack.id).png"
                try await renderRetinaPNG(
                    ZStack {
                        HStack(spacing: 0) {
                            simulatedDesktopBackdrop(isDark: true)
                            simulatedDesktopBackdrop(isDark: false)
                        }
                        HStack(spacing: 20) {
                            themeDrawerSpecimen(pack: pack, isDark: true)
                                .environment(\.colorScheme, .dark)
                            themeDrawerSpecimen(pack: pack, isDark: false)
                                .environment(\.colorScheme, .light)
                        }
                        .padding(22)
                    },
                    size: showcaseSize,
                    isDark: pack.id != "daylight-paper",
                    to: dir.appendingPathComponent(fileName)
                )
                generated.append((fileName, showcaseSize))
            }

            // Verify all 16 PNGs exist, are non-empty, and are true 2x Retina pixel dimensions
            #expect(generated.count == 16)
            for (name, ptSize) in generated {
                let fileURL = dir.appendingPathComponent(name)
                #expect(FileManager.default.fileExists(atPath: fileURL.path), "Missing acceptance PNG: \(name)")
                let data = try Data(contentsOf: fileURL)
                #expect(data.count > 10_000, "PNG \(name) unexpectedly tiny (\(data.count) bytes)")
                let rep = try #require(NSBitmapImageRep(data: data), "Invalid PNG bytes for \(name)")
                #expect(rep.pixelsWide == Int((ptSize.width * 2.0).rounded()), "Expected 2x width for \(name)")
                #expect(rep.pixelsHigh == Int((ptSize.height * 2.0).rounded()), "Expected 2x height for \(name)")
            }

            // Verify zero clipped straight-line shadow cutoff step inside the 8pt scroll gutter
            // of the real Tactile Studio Dark & Light Clipboard drawers.
            try assertNoShadowCutoffStepInClipboardDrawer(pngURL: clipboardPngURL)

            // Verify zero clipped straight-line shadow cutoff step inside CalendarDrawerView's
            // outer left/right/top scroll & clip gutters in Tactile Studio Dark & Light.
            for (label, rep) in calendarSpecimens {
                try assertNoShadowCutoffStepInCalendarDrawer(label: label, rep: rep)
            }
        } else {
            // Representative lightweight 2x Retina PNG render (verifies full hosting + 2x bitmap + PNG encoding path)
            let specimenPack = BuiltInThemePacks.tactileStudio
            theme.resetOverrides(for: specimenPack.id)
            theme.selectThemePack(id: specimenPack.id)
            let specimenSize = CGSize(width: 342, height: 396)
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-lightweight-retina-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let rendered = try await renderRetinaPNG(
                ZStack {
                    simulatedDesktopBackdrop(isDark: true)
                    themeDrawerSpecimen(pack: specimenPack, isDark: true)
                        .padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)),
                size: specimenSize,
                isDark: true,
                to: tempURL
            )
            #expect(rendered.pixelsWide == Int((specimenSize.width * 2.0).rounded()))
            #expect(rendered.pixelsHigh == Int((specimenSize.height * 2.0).rounded()))
            #expect(rendered.byteCount > 10_000)
            let decodedData = try Data(contentsOf: tempURL)
            let decodedRep = try #require(NSBitmapImageRep(data: decodedData))
            #expect(decodedRep.pixelsWide == rendered.pixelsWide)
            #expect(decodedRep.pixelsHigh == rendered.pixelsHigh)

            // Unconditional shadow-gutter non-clipping verification on real Tactile Studio
            // Dark & Light Clipboard and Calendar drawers (in-memory 2x Retina bitmaps).
            theme.resetOverrides(for: "tactile-studio")
            theme.selectThemePack(id: "tactile-studio")
            let clipboardHalves = try await renderClipboardDrawerHalfBitmaps()
            for (label, rep) in clipboardHalves {
                assertNoShadowCutoffStepInClipboardDrawer(label: label, rep: rep, originX: 18)
            }

            let calendarSpecimens = try await renderCalendarDrawerBitmaps()
            for (label, rep) in calendarSpecimens {
                try assertNoShadowCutoffStepInCalendarDrawer(label: label, rep: rep)
            }
        }

        // 3. Automated optical pixel-delta & Dark/Light appearance resolution verification
        //    across all 5 built-in themes on flat 2x Retina drawer background patches.
        //    Ensures anodizedMetal, etchedSlate, cottonPaper, and ceramicMatte grain are genuinely
        //    perceptible (and not crushed to sub-bit noise), liquid-native stays smooth, and every
        //    built-in theme resolves cleanly between Dark and Light appearances.
        for pack in BuiltInThemePacks.all {
            let lightStats = try await measureFlatDrawerGrainDelta(pack: pack, isDark: false)
            let darkStats = try await measureFlatDrawerGrainDelta(pack: pack, isDark: true)

            #expect(
                darkStats.meanLuminance < lightStats.meanLuminance - 0.15,
                "\(pack.id) failed Dark/Light appearance resolution: darkLuma=\(darkStats.meanLuminance), lightLuma=\(lightStats.meanLuminance)"
            )

            switch pack.id {
            case "obsidian-mono", "sheikah-slate", "daylight-paper":
                for (dark, stats) in [(false, lightStats), (true, darkStats)] {
                    #expect(
                        stats.maxDeltaRGB >= 4.5,
                        "\(pack.id) dark=\(dark) grain peak ΔRGB too low: \(stats.maxDeltaRGB)"
                    )
                    #expect(
                        stats.meanDeltaRGB >= 0.85 && stats.meanDeltaRGB <= 7.0,
                        "\(pack.id) dark=\(dark) grain mean ΔRGB out of target range: \(stats.meanDeltaRGB)"
                    )
                }
            case "tactile-studio":
                for (dark, stats) in [(false, lightStats), (true, darkStats)] {
                    #expect(
                        stats.maxDeltaRGB >= 0.9,
                        "tactile-studio dark=\(dark) ceramicMatte peak ΔRGB too low: \(stats.maxDeltaRGB)"
                    )
                    #expect(
                        stats.meanDeltaRGB >= 0.12 && stats.meanDeltaRGB <= 4.0,
                        "tactile-studio dark=\(dark) ceramicMatte mean ΔRGB out of target range: \(stats.meanDeltaRGB)"
                    )
                }
            case "liquid-native":
                for (dark, stats) in [(false, lightStats), (true, darkStats)] {
                    #expect(
                        stats.meanDeltaRGB <= 1.5,
                        "liquid-native dark=\(dark) frosted surface unexpectedly noisy: mean ΔRGB=\(stats.meanDeltaRGB)"
                    )
                }
            default:
                break
            }
        }
    }

    private func measureFlatDrawerGrainDelta(
        pack: PurahThemePack,
        isDark: Bool
    ) async throws -> (meanDeltaRGB: Double, maxDeltaRGB: Double, meanLuminance: Double) {
        let theme = ThemeManager.shared
        theme.selectThemePack(id: pack.id)
        let scheme: ColorScheme = isDark ? .dark : .light
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: scheme)
        let patchSize = CGSize(width: 140, height: 140)

        let patchView = ZStack {
            Rectangle().fill(isDark ? Color(hex: "#0D1528") : Color(hex: "#E6EBF2"))
            Color.clear
                .frame(width: 120, height: 120)
                .liquidDrawerBackground(
                    shape: PurahDrawerShape.composite(edge: .right, radius: 10),
                    accentColor: tokens.primaryAccent
                )
        }
        let rawRep = try renderRetinaBitmap(patchView, size: patchSize, isDark: isDark, settleInterval: 0.01)
        let pngData = try #require(rawRep.representation(using: .png, properties: [:]))
        let rep = try #require(NSBitmapImageRep(data: pngData))
        await Task.yield()

        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        let xStart = 48
        let xEnd = min(w - 48, 224)
        let yStart = 48
        let yEnd = min(h - 48, 224)

        var sumDelta = 0.0
        var sumLuminance = 0.0
        var maxDelta = 0.0
        var count = 0

        for y in yStart..<(yEnd - 1) {
            for x in xStart..<(xEnd - 1) {
                guard let c0 = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let cx = rep.colorAt(x: x + 1, y: y)?.usingColorSpace(.deviceRGB),
                      let cy = rep.colorAt(x: x, y: y + 1)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                let luma = 0.2126 * Double(c0.redComponent)
                    + 0.7152 * Double(c0.greenComponent)
                    + 0.0722 * Double(c0.blueComponent)
                sumLuminance += luma

                let dxR = abs(c0.redComponent - cx.redComponent) * 255.0
                let dxG = abs(c0.greenComponent - cx.greenComponent) * 255.0
                let dxB = abs(c0.blueComponent - cx.blueComponent) * 255.0
                let dyR = abs(c0.redComponent - cy.redComponent) * 255.0
                let dyG = abs(c0.greenComponent - cy.greenComponent) * 255.0
                let dyB = abs(c0.blueComponent - cy.blueComponent) * 255.0

                let localMaxX = max(dxR, max(dxG, dxB))
                let localMaxY = max(dyR, max(dyG, dyB))
                let meanPair = (dxR + dxG + dxB + dyR + dyG + dyB) / 6.0
                sumDelta += meanPair
                maxDelta = max(maxDelta, max(localMaxX, localMaxY))
                count += 1
            }
        }
        try #require(count > 0)
        return (sumDelta / Double(count), maxDelta, sumLuminance / Double(count))
    }

    private func renderPNGForAllFiveThemes(isDark: Bool, size: CGSize, to url: URL) async throws {
        // Render each column into its own 2x NSImage over its simulated wallpaper slice while
        // ThemeManager.shared points at that exact pack, then composite all 5 side-by-side.
        let theme = ThemeManager.shared
        let colSize = CGSize(width: 342, height: 396)
        var columnImages: [NSImage] = []
        for pack in BuiltInThemePacks.all {
            theme.selectThemePack(id: pack.id)
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-col-\(pack.id)-\(isDark)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let wrapped = ZStack {
                simulatedDesktopBackdrop(isDark: isDark)
                themeDrawerSpecimen(pack: pack, isDark: isDark)
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            try await renderRetinaPNG(
                wrapped,
                size: colSize,
                isDark: isDark,
                to: tempURL
            )
            if let img = NSImage(contentsOf: tempURL) {
                columnImages.append(img)
            }
        }

        let composed = ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(hex: "#0D1528"), Color(hex: "#192647")]
                    : [Color(hex: "#BFD9F2"), Color(hex: "#E6D5EB")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(spacing: 10) {
                ForEach(Array(columnImages.enumerated()), id: \.offset) { _, image in
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: colSize.width, height: colSize.height)
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
        }
        try await renderRetinaPNG(composed, size: size, isDark: isDark, to: url)
    }

    // MARK: - Acceptance Sheet 08: Calendar & Todo Composite Gutters

    @ViewBuilder
    private func hostCompositeDrawerFrame<Content: View>(
        title: String,
        icon: String,
        accent: Color,
        drawerWidth: CGFloat = 340,
        drawerHeight: CGFloat = 460,
        isDark: Bool,
        pack: PurahThemePack,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let scheme: ColorScheme = isDark ? .dark : .light
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: scheme)
        let drawerShape = PurahDrawerShape.composite(
            edge: .right,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )
        let padV = min(CGFloat(tokens.geometry.drawerPadding), max(6, drawerHeight * 0.12))

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accent.adaptiveInk(for: scheme))
                Text(title)
                    .font(tokens.displayFont(size: 12.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                Spacer(minLength: 4)
                PurahHeaderGroup(showsSurface: true) {
                    PurahHeaderButton(systemImage: "gearshape", help: "Settings") {}
                    PurahPinButton(isPinned: true, tintColor: accent, showsDisc: false) {}
                }
            }
            .frame(height: 22)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, padV)
        .frame(width: drawerWidth, height: drawerHeight, alignment: .topTrailing)
        .clipped()
        .liquidDrawerBackground(shape: drawerShape, accentColor: accent)
        .environment(\.colorScheme, scheme)
        .fontDesign(tokens.fontDesign)
        .tint(accent)
    }

    private func makeSeededCalendarState(
        defaults: UserDefaults,
        now: Date
    ) -> CalendarPluginState {
        let storage = ScopedPluginStorage(pluginId: "calendar", defaults: defaults)
        let state = CalendarPluginState(
            storage: storage,
            permissionStatus: { .authorized },
            eventFetcher: { _ in [] }
        )
        state.scope = .next7Days
        state.isDecomposed = false
        state.maxRailEvents = 3
        state.isUsingRealCalendar = true

        let cal = Foundation.Calendar.current
        let tomorrowStart = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let dayAfterStart = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now))!

        state.events = [
            CalendarEventItem(
                id: "evt-up-next",
                title: "Architecture & Tactile Sync",
                location: "Studio Room 4A",
                calendarTitle: "Engineering",
                colorHex: "#0A84FF",
                url: URL(string: "https://meet.example.com/purah"),
                notes: "Verify 7pt scroll gutters and stepped progressive disclosure.",
                startTime: now.addingTimeInterval(420),
                endTime: now.addingTimeInterval(3_120)
            ),
            CalendarEventItem(
                id: "evt-tomorrow-allday",
                title: "Release Freeze Window",
                location: "",
                calendarTitle: "Release",
                colorHex: "#FF9F0A",
                startTime: tomorrowStart,
                endTime: tomorrowStart.addingTimeInterval(86_400),
                isAllDay: true
            ),
            CalendarEventItem(
                id: "evt-tomorrow-1",
                title: "Design Critique · Edge Rails",
                location: "Apple Park",
                calendarTitle: "Design",
                colorHex: "#30D158",
                url: URL(string: "https://meet.example.com/design"),
                startTime: tomorrowStart.addingTimeInterval(10 * 3_600),
                endTime: tomorrowStart.addingTimeInterval(11 * 3_600)
            ),
            CalendarEventItem(
                id: "evt-tomorrow-2",
                title: "Metal Shader Benchmark",
                location: "Lab 2",
                calendarTitle: "Graphics",
                colorHex: "#BF5AF2",
                startTime: tomorrowStart.addingTimeInterval(14 * 3_600),
                endTime: tomorrowStart.addingTimeInterval(15 * 3_600)
            ),
            CalendarEventItem(
                id: "evt-fri-1",
                title: "Weekly Kernel Triage",
                location: "Huddle",
                calendarTitle: "Engineering",
                colorHex: "#0A84FF",
                startTime: dayAfterStart.addingTimeInterval(9.5 * 3_600),
                endTime: dayAfterStart.addingTimeInterval(10.5 * 3_600)
            ),
            CalendarEventItem(
                id: "evt-fri-2",
                title: "Weekend Prep Checklist",
                location: "Personal",
                calendarTitle: "Personal",
                colorHex: "#FF453A",
                startTime: dayAfterStart.addingTimeInterval(16 * 3_600),
                endTime: dayAfterStart.addingTimeInterval(17 * 3_600)
            )
        ]
        return state
    }

    private func makeSeededTodoState(defaults: UserDefaults, now: Date) -> TodoPluginState {
        let storage = ScopedPluginStorage(pluginId: "todo", defaults: defaults)
        let state = TodoPluginState(storage: storage)
        state.todos = [
            TodoItem(
                id: "todo-1",
                title: "Audit Calendar scroll gutter shadows",
                listTitle: "Purah",
                listColorHex: "#FF453A",
                dueDate: now.addingTimeInterval(-3_600),
                isCompleted: false,
                recurrence: TodoRecurrence(frequency: .daily)
            ),
            TodoItem(
                id: "todo-2",
                title: "Verify +N More Clipboard overview clips",
                listTitle: "Engineering",
                listColorHex: "#FF9F0A",
                dueDate: now.addingTimeInterval(5_400),
                isCompleted: false
            ),
            TodoItem(
                id: "todo-3",
                title: "Check Vitals 5m stepped band height",
                listTitle: "Performance",
                listColorHex: "#30D158",
                dueDate: now.addingTimeInterval(86_400),
                isCompleted: false
            ),
            TodoItem(
                id: "todo-4",
                title: "Sync Retina gallery 08..11",
                listTitle: "QA",
                listColorHex: "#0A84FF",
                dueDate: now.addingTimeInterval(172_800),
                isCompleted: false
            ),
            TodoItem(
                id: "todo-5",
                title: "Release signed build",
                listTitle: "Release",
                listColorHex: "#BF5AF2",
                dueDate: nil,
                isCompleted: false
            ),
            TodoItem(
                id: "todo-6",
                title: "Ship Tactile Studio Material v2",
                listTitle: "Design",
                listColorHex: "#30D158",
                dueDate: now.addingTimeInterval(-86_400),
                isCompleted: true
            )
        ]
        return state
    }

    private func renderCalendarDrawerBitmaps() async throws -> [(label: String, rep: NSBitmapImageRep)] {
        let pack = BuiltInThemePacks.tactileStudio
        let colSize = CGSize(width: 360, height: 484)
        let now = Date()
        var calendarBitmaps: [(String, NSBitmapImageRep)] = []

        for isDark in [true, false] {
            let defaults = TestDefaults.make(TestDefaults.uniqueName("acceptance_cal_gutter_\(isDark)"))
            let store = PurahWorkspaceStore(userDefaults: defaults)
            let calState = makeSeededCalendarState(defaults: defaults, now: now)
            store._calendarEvents = calState.events

            let calAccent = Color(hex: pack.resolvedVariant(forDark: isDark).podPalette["calendar"] ?? "#0A84FF")
            let calView = ZStack {
                simulatedDesktopBackdrop(isDark: isDark)
                hostCompositeDrawerFrame(
                    title: "Calendar Timeline",
                    icon: "calendar",
                    accent: calAccent,
                    drawerWidth: 340,
                    drawerHeight: 460,
                    isDark: isDark,
                    pack: pack
                ) {
                    CalendarDrawerView(state: calState, store: store)
                }
            }
            let calRep = try renderRetinaBitmap(calView, size: colSize, isDark: isDark, settleInterval: 0.025)
            calendarBitmaps.append((isDark ? "Dark" : "Light", calRep))
            await Task.yield()
        }

        try #require(calendarBitmaps.count == 2)
        return calendarBitmaps
    }

    private func renderCalendarAndTodoCompositeGutters(
        size: CGSize,
        to url: URL
    ) async throws -> [(label: String, rep: NSBitmapImageRep)] {
        let pack = BuiltInThemePacks.tactileStudio
        let colSize = CGSize(width: 360, height: 484)
        let now = Date()
        var columnImages: [NSImage] = []
        var calendarBitmaps: [(String, NSBitmapImageRep)] = []

        for isDark in [true, false] {
            let defaults = TestDefaults.make(TestDefaults.uniqueName("acceptance_cal_todo_\(isDark)"))
            let store = PurahWorkspaceStore(userDefaults: defaults)
            let calState = makeSeededCalendarState(defaults: defaults, now: now)
            let todoState = makeSeededTodoState(defaults: defaults, now: now)
            store._calendarEvents = calState.events
            store._todos = todoState.todos

            let calAccent = Color(hex: pack.resolvedVariant(forDark: isDark).podPalette["calendar"] ?? "#0A84FF")
            let calTempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-cal-\(isDark)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: calTempURL) }

            let calView = ZStack {
                simulatedDesktopBackdrop(isDark: isDark)
                hostCompositeDrawerFrame(
                    title: "Calendar Timeline",
                    icon: "calendar",
                    accent: calAccent,
                    drawerWidth: 340,
                    drawerHeight: 460,
                    isDark: isDark,
                    pack: pack
                ) {
                    CalendarDrawerView(state: calState, store: store)
                }
            }
            try await renderRetinaPNG(calView, size: colSize, isDark: isDark, to: calTempURL)
            let calData = try Data(contentsOf: calTempURL)
            let calRep = try #require(NSBitmapImageRep(data: calData))
            calendarBitmaps.append((isDark ? "Dark" : "Light", calRep))
            if let img = NSImage(contentsOf: calTempURL) {
                columnImages.append(img)
            }

            let todoAccent = Color(hex: pack.resolvedVariant(forDark: isDark).podPalette["todo"] ?? "#30D158")
            let todoTempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-todo-\(isDark)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: todoTempURL) }

            let todoView = ZStack {
                simulatedDesktopBackdrop(isDark: isDark)
                hostCompositeDrawerFrame(
                    title: "Reminders & Todos",
                    icon: "checklist",
                    accent: todoAccent,
                    drawerWidth: 340,
                    drawerHeight: 460,
                    isDark: isDark,
                    pack: pack
                ) {
                    TodoDrawerView(state: todoState, store: store)
                }
            }
            try await renderRetinaPNG(todoView, size: colSize, isDark: isDark, to: todoTempURL)
            if let img = NSImage(contentsOf: todoTempURL) {
                columnImages.append(img)
            }
        }

        try #require(columnImages.count == 4)

        let board = ZStack {
            LinearGradient(
                colors: [Color(hex: "#0D1528"), Color(hex: "#1A243B")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(spacing: 6) {
                ForEach(Array(columnImages.enumerated()), id: \.offset) { _, image in
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: colSize.width, height: colSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(12)
        }

        try await renderRetinaPNG(board, size: size, isDark: true, to: url)
        return calendarBitmaps
    }

    private func assertNoShadowCutoffStepInCalendarDrawer(
        label: String,
        rep: NSBitmapImageRep
    ) throws {
        // 360x484 column centers a 340x460 drawer at x_pt 10..350, y_pt 12..472.
        // Host .padding(.leading, 14) / .trailing 12 / .vertical 12 puts makeDrawerView at:
        // x_px 48..676, y_px 108..920 (2x Retina).
        // With 7pt horizontal & 5-6pt vertical gutters inside CalendarDrawerView,
        // the outer clip boundary pixels (dx = 2..5 inside x_px 48 and 676, dy = 2..4 below y_px 108)
        // must exhibit smooth shadow decay with maxDeltaRGB <= 6.0.
        let leftEdgePx = 48
        let rightEdgePx = 676
        let topEdgePx = 108

        var maxLeftStep = 0.0
        var maxRightStep = 0.0
        for y in 124..<896 {
            for dx in 2..<6 {
                if let c0 = rep.colorAt(x: leftEdgePx + dx, y: y)?.usingColorSpace(.deviceRGB),
                   let c1 = rep.colorAt(x: leftEdgePx + dx + 1, y: y)?.usingColorSpace(.deviceRGB) {
                    let d = max(
                        abs(c0.redComponent - c1.redComponent) * 255.0,
                        max(abs(c0.greenComponent - c1.greenComponent) * 255.0, abs(c0.blueComponent - c1.blueComponent) * 255.0)
                    )
                    maxLeftStep = max(maxLeftStep, d)
                }
                if let c0 = rep.colorAt(x: rightEdgePx - dx, y: y)?.usingColorSpace(.deviceRGB),
                   let c1 = rep.colorAt(x: rightEdgePx - dx - 1, y: y)?.usingColorSpace(.deviceRGB) {
                    let d = max(
                        abs(c0.redComponent - c1.redComponent) * 255.0,
                        max(abs(c0.greenComponent - c1.greenComponent) * 255.0, abs(c0.blueComponent - c1.blueComponent) * 255.0)
                    )
                    maxRightStep = max(maxRightStep, d)
                }
            }
        }
        #expect(maxLeftStep <= 6.0, "\(label) Calendar left gutter clipped shadow step: ΔRGB=\(maxLeftStep)")
        #expect(maxRightStep <= 6.0, "\(label) Calendar right gutter clipped shadow step: ΔRGB=\(maxRightStep)")

        var maxTopStep = 0.0
        for x in (leftEdgePx + 24)..<(rightEdgePx - 24) {
            for dy in 2..<5 {
                if let c0 = rep.colorAt(x: x, y: topEdgePx + dy)?.usingColorSpace(.deviceRGB),
                   let c1 = rep.colorAt(x: x, y: topEdgePx + dy + 1)?.usingColorSpace(.deviceRGB) {
                    let d = max(
                        abs(c0.redComponent - c1.redComponent) * 255.0,
                        max(abs(c0.greenComponent - c1.greenComponent) * 255.0, abs(c0.blueComponent - c1.blueComponent) * 255.0)
                    )
                    maxTopStep = max(maxTopStep, d)
                }
            }
        }
        #expect(maxTopStep <= 6.0, "\(label) Calendar top gutter clipped shadow step: ΔRGB=\(maxTopStep)")
    }

    // MARK: - Acceptance Sheets 09 & 10: All 6 Decomposed Stepped Pods (Compact & 110pt Stretched)

    private struct SixPodFixture {
        let store: PurahWorkspaceStore
        let calendarPlugin: CalendarPlugin
        let todoPlugin: TodoPlugin
        let vitalsPlugin: HardwareVitalsPlugin
        let scriptsPlugin: ScriptRunwayPlugin
        let clipboardPlugin: ClipboardPlugin
        let aiPlugin: AIAssistantPlugin
        let cleanup: () -> Void

        @MainActor
        func steppedEntries() -> [(label: String, podId: String, plugin: any PurahPodPlugin, subItemId: String, minHeight: CGFloat, width: CGFloat)] {
            [
                ("Calendar", "calendar", calendarPlugin, calendarPlugin.steppedItems(context: context(for: "calendar", height: 40)).first?.id ?? "evt-1", 40, 310),
                ("Todo", "todo", todoPlugin, todoPlugin.steppedItems(context: context(for: "todo", height: 48)).first?.id ?? "todo-1", 48, 340),
                ("Hardware Vitals", "vitals", vitalsPlugin, "vitals-cpu", 56, 300),
                ("Script Runway", "scripts", scriptsPlugin, "scripts-flush", 56, 300),
                ("Clipboard", "clipboard", clipboardPlugin, clipboardPlugin.steppedItems(context: context(for: "clipboard", height: 42)).first?.id ?? "clip-1", 42, 290),
                ("AI Assistant", "ai", aiPlugin, "ai-translate", 52, 340)
            ]
        }

        @MainActor
        func context(for podId: String, height: CGFloat, width: CGFloat = 340, visibleIDs: Set<String> = []) -> PurahPluginContext {
            let pod = store.pods.first(where: { $0.id == podId }) ?? SlotPod(
                id: podId,
                name: podId.capitalized,
                systemIcon: "sparkles",
                edge: .right,
                range: .init(start: 0.1, length: 0.25),
                ambientStyle: .ghostDot,
                preferredZone: .goldenAction,
                ergonomicWeight: 35
            )
            let accent = ThemeManager.shared.palette.podColor(for: podId, store: store)
            return PurahPluginContext(
                pod: pod,
                edge: .right,
                railWidth: 8.0,
                slotHeight: height,
                drawerWidth: width,
                isExpanded: true,
                isPinned: false,
                accentColor: accent,
                palette: ThemeManager.shared.palette,
                store: store,
                visibleSubItemIds: visibleIDs,
                requestExpand: {},
                requestDismiss: {},
                togglePin: {}
            )
        }
    }

    private func makeIsolatedSixPodFixture(overflowMode: Bool) throws -> SixPodFixture {
        let suiteName = TestDefaults.uniqueName("acceptance_six_pods")
        let defaults = TestDefaults.make(suiteName)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let now = Date()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-six-pods-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let (clipService, clipCleanup) = SystemClipboardSyncService.createIsolatedTestService()

        // 1. Calendar
        let calState = makeSeededCalendarState(defaults: defaults, now: now)
        calState.isDecomposed = true
        calState.maxRailEvents = overflowMode ? 3 : 4
        if !overflowMode {
            calState.events = [calState.events[0]]
        }
        let calPlugin = CalendarPlugin(state: calState)

        // 2. Todo
        let todoState = makeSeededTodoState(defaults: defaults, now: now)
        todoState.maxRailTodos = overflowMode ? 3 : 4
        if !overflowMode {
            todoState.todos = [todoState.todos[0]]
        }
        let todoPlugin = TodoPlugin(state: todoState)
        todoPlugin.setDecomposed(true, store: store)

        // 3. Vitals
        let vitalsDir = tempDir.appendingPathComponent("vitals", isDirectory: true)
        try FileManager.default.createDirectory(at: vitalsDir, withIntermediateDirectories: true)
        let vitalsService = HardwareVitalsService(
            storageDirectory: vitalsDir,
            processNetworkSampler: ProcessNetworkSampler(runner: { nil }),
            diskIOProbe: { (0, 0, 0, 0) },
            batteryProbe: { (84, false, "Battery", 95, 110, 32, true, 12.1, -9, 210, "Normal", 9, 12.1, 0.74, 0, 5000, 5400) }
        )
        vitalsService.isDrawerVisible = true
        vitalsService.refreshMetrics(includeProcesses: false)
        let vitalsState = VitalsPluginState(
            storage: ScopedPluginStorage(pluginId: "vitals", defaults: defaults),
            vitalsService: vitalsService
        )
        vitalsState.isDecomposed = true
        vitalsState.setScope(.minutes5, for: .cpu)
        vitalsState.enabledMetrics = overflowMode ? [.cpu, .gpu, .ram, .power] : [.cpu]
        let vitalsPlugin = HardwareVitalsPlugin(state: vitalsState)

        // 4. Scripts
        let scriptsState = ScriptsPluginState(storage: ScopedPluginStorage(pluginId: "scripts", defaults: defaults))
        scriptsState.isDecomposed = true
        let sampleScript = ScriptActionItem(
            id: "flush",
            name: "Flush DNS Cache",
            systemIcon: "network",
            commandType: .shell,
            scriptContent: "sudo dscacheutil -flushcache && sudo killall -HUP mDNSResponder",
            description: "Clear local macOS resolver cache"
        )
        scriptsState.actions = [sampleScript]
        scriptsState.enabledActionIds = [sampleScript.id]
        let scriptsPlugin = ScriptRunwayPlugin(state: scriptsState)

        // 5. Clipboard
        let imgURL = clipService.storageDirectory.appendingPathComponent("images/thumb.png")
        try FileManager.default.createDirectory(at: imgURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try synthesizeSamplePNG(at: imgURL)
        let clipItems: [ClipboardItem] = [
            ClipboardItem(
                id: "clip-1",
                type: .text("Conform to PurahPodPlugin & PurahSurfaceTokens for zero-clip tactile surfaces.\nlet gutter = 7.0\nlet scale = rowScale(cardH)"),
                isFavorite: true
            ),
            ClipboardItem(
                id: "clip-2",
                type: .color(hex: "#00E5A3", red: 0.0, green: 0.90, blue: 0.64, alpha: 1.0),
                isFavorite: true
            ),
            ClipboardItem(
                id: "clip-3",
                type: .image(filePath: imgURL.path, thumbnailPath: imgURL.path, pixelWidth: 92, pixelHeight: 92, byteSize: 4096),
                isFavorite: false
            ),
            ClipboardItem(
                id: "clip-4",
                type: .text("swift test --disable-sandbox --no-parallel"),
                isFavorite: false
            ),
            ClipboardItem(
                id: "clip-5",
                type: .color(hex: "#FF6B35", red: 1.0, green: 0.42, blue: 0.21, alpha: 1.0),
                isFavorite: false
            ),
            ClipboardItem(
                id: "clip-6",
                type: .text("git checkout -b fix/calendar-and-decomposed-tactile-polish"),
                isFavorite: false
            )
        ]
        let clipState = ClipboardPluginState(
            storage: ScopedPluginStorage(pluginId: "clipboard", defaults: defaults),
            service: clipService
        )
        clipState.isDecomposed = true
        clipState.maxRailItems = overflowMode ? 3 : 4
        clipState.items = overflowMode ? clipItems : [clipItems[0]]
        let clipPlugin = ClipboardPlugin(state: clipState)

        // 6. AI Assistant
        let aiDir = tempDir.appendingPathComponent("ai", isDirectory: true)
        try FileManager.default.createDirectory(at: aiDir, withIntermediateDirectories: true)
        let aiFileStorage = PurahPluginFileStorage(pluginId: "ai", customBaseDirectory: aiDir)
        let aiRepo = PurahDiskRepository<AIChatSession>(pluginId: "ai", customStorage: aiFileStorage)
        let aiState = AIAssistantPluginState(
            storage: ScopedPluginStorage(pluginId: "ai", defaults: defaults),
            repository: aiRepo
        )
        aiState.isDecomposed = true
        let role = AIRolePreset(
            id: "translate",
            title: "Translate",
            systemIcon: "globe",
            systemPrompt: "Translate cleanly",
            isEnabled: true,
            colorHex: "#0A84FF"
        )
        aiState.rolePresets = [role]
        let aiPlugin = AIAssistantPlugin(state: aiState)

        store._calendarEvents = calState.events
        store._todos = todoState.todos
        store._isVitalsDecomposed = true
        store._isScriptsDecomposed = true
        store._isAIDecomposed = true
        store.clipboardMaxRailItems = clipState.maxRailItems
        store._vitalsEnabledMetrics = vitalsState.enabledMetrics
        store._scriptsEnabledActionIds = scriptsState.enabledActionIds
        store._aiRolePresets = [role]

        for idx in store.pods.indices {
            store.pods[idx].edge = .right
            store.pods[idx].isEnabled = true
            store.pods[idx].majorGroupId = nil
        }

        return SixPodFixture(
            store: store,
            calendarPlugin: calPlugin,
            todoPlugin: todoPlugin,
            vitalsPlugin: vitalsPlugin,
            scriptsPlugin: scriptsPlugin,
            clipboardPlugin: clipPlugin,
            aiPlugin: aiPlugin,
            cleanup: {
                vitalsService.stopMonitoring()
                clipCleanup()
                defaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempDir)
            }
        )
    }

    private func renderSixDecomposedSteppedPods(
        isDark: Bool,
        size: CGSize,
        to url: URL
    ) async throws {
        let targetPackIDs = ["tactile-studio", "sheikah-slate", "obsidian-mono", "daylight-paper"]
        let theme = ThemeManager.shared
        let colSize = CGSize(width: 408, height: 1152)
        var columnImages: [NSImage] = []

        for packId in targetPackIDs {
            let pack = try #require(BuiltInThemePacks.builtIn(id: packId))
            theme.selectThemePack(id: pack.id)
            let fixture = try makeIsolatedSixPodFixture(overflowMode: false)
            defer { fixture.cleanup() }
            let entries = fixture.steppedEntries()
            fixture.store.pinnedDrawerItemIds = Set(entries.map(\.subItemId))

            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-stepped-\(packId)-\(isDark)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            let scheme: ColorScheme = isDark ? .dark : .light
            let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: scheme)

            let columnView = ZStack {
                simulatedDesktopBackdrop(isDark: isDark)

                VStack(alignment: .trailing, spacing: 10) {
                    HStack {
                        Text("\(pack.name) · \(isDark ? "Dark" : "Light")")
                            .font(tokens.displayFont(size: 12.5, weight: .bold))
                            .foregroundColor(isDark ? .white : Color.slateInk)
                        Spacer()
                        Text("Compact + 110pt")
                            .font(tokens.monoFont(size: 8.5, weight: .semibold))
                            .foregroundColor((isDark ? Color.white : Color.slateInk).opacity(0.75))
                    }

                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        VStack(alignment: .trailing, spacing: 6) {
                            // 1. Compact 1-row chip at minChipHeight
                            SteppedRailContainerView(
                                plugin: entry.plugin,
                                pod: SlotPod(
                                    id: entry.podId,
                                    name: entry.label,
                                    systemIcon: "sparkles",
                                    edge: .right,
                                    range: .init(start: 0.1, length: 0.1),
                                    ambientStyle: .ghostDot,
                                    preferredZone: .goldenAction,
                                    ergonomicWeight: 30,
                                    drawerWidth: entry.width
                                ),
                                context: fixture.context(for: entry.podId, height: entry.minHeight, width: entry.width),
                                totalHeight: entry.minHeight,
                                edge: .right,
                                store: fixture.store,
                                startY: 100,
                                screenHeight: 900
                            )
                            .frame(width: 380, height: entry.minHeight, alignment: .trailing)

                            // 2. Stretched 110pt progressive disclosure chip
                            SteppedRailContainerView(
                                plugin: entry.plugin,
                                pod: SlotPod(
                                    id: entry.podId,
                                    name: entry.label,
                                    systemIcon: "sparkles",
                                    edge: .right,
                                    range: .init(start: 0.1, length: 0.2),
                                    ambientStyle: .ghostDot,
                                    preferredZone: .goldenAction,
                                    ergonomicWeight: 30,
                                    drawerWidth: entry.width
                                ),
                                context: fixture.context(for: entry.podId, height: 110, width: entry.width),
                                totalHeight: 110,
                                edge: .right,
                                store: fixture.store,
                                startY: 200,
                                screenHeight: 900
                            )
                            .frame(width: 380, height: 110, alignment: .trailing)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            try await renderRetinaPNG(columnView, size: colSize, isDark: isDark, to: tempURL)
            if let img = NSImage(contentsOf: tempURL) {
                columnImages.append(img)
            }
        }

        try #require(columnImages.count == 4)

        let board = ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(hex: "#0D1528"), Color(hex: "#192647")]
                    : [Color(hex: "#BFD9F2"), Color(hex: "#E6D5EB")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(spacing: 10) {
                ForEach(Array(columnImages.enumerated()), id: \.offset) { _, image in
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: colSize.width, height: colSize.height)
                }
            }
            .padding(14)
        }

        try await renderRetinaPNG(board, size: size, isDark: isDark, to: url)
    }

    // MARK: - Acceptance Sheet 11: +N More Merged Overviews (Tactile Studio & Sheikah Slate Dark)

    private func renderDecomposedPlusNMoreOverviews(
        size: CGSize,
        to url: URL
    ) async throws {
        let targetPackIDs = ["tactile-studio", "sheikah-slate"]
        let theme = ThemeManager.shared
        let colSize = CGSize(width: 576, height: 892)
        var columnImages: [NSImage] = []

        for packId in targetPackIDs {
            let pack = try #require(BuiltInThemePacks.builtIn(id: packId))
            theme.selectThemePack(id: pack.id)
            let fixture = try makeIsolatedSixPodFixture(overflowMode: true)
            defer { fixture.cleanup() }

            // Verify Clipboard +N More returns real overflow content (NOT Clipboard Empty)
            let clipOverviewCtx = fixture.context(
                for: "clipboard",
                height: 260,
                width: 360,
                visibleIDs: Set(fixture.clipboardPlugin.state.items.prefix(2).map { "clipboard-\($0.id)" })
            )
            #expect(fixture.clipboardPlugin.makeOverviewDrawerContent(context: clipOverviewCtx) != nil)

            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-overviews-\(packId)-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: .dark)
            let smartFoldSpecs: [(label: String, podId: String, moreId: String, plugin: any PurahPodPlugin)] = [
                ("Calendar +N More", "calendar", "calendar_more_events", fixture.calendarPlugin),
                ("Todo +N More", "todo", "todo_more_items", fixture.todoPlugin),
                ("Clipboard +N More", "clipboard", "clipboard_more_items", fixture.clipboardPlugin)
            ]
            fixture.store.pinnedDrawerItemIds = Set(smartFoldSpecs.map(\.moreId))

            let columnView = ZStack {
                simulatedDesktopBackdrop(isDark: true)

                VStack(alignment: .trailing, spacing: 10) {
                    HStack {
                        Text("\(pack.name) · +N More Merged Overviews (360×260)")
                            .font(tokens.displayFont(size: 13, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                    }

                    ForEach(Array(smartFoldSpecs.enumerated()), id: \.offset) { _, spec in
                        SteppedRailContainerView(
                            plugin: spec.plugin,
                            pod: SlotPod(
                                id: spec.podId,
                                name: spec.label,
                                systemIcon: "ellipsis",
                                edge: .right,
                                range: .init(start: 0.1, length: 0.3),
                                ambientStyle: .ghostDot,
                                preferredZone: .goldenAction,
                                ergonomicWeight: 35,
                                drawerWidth: 360.0
                            ),
                            context: fixture.context(for: spec.podId, height: 260, width: 360),
                            totalHeight: 260,
                            edge: .right,
                            store: fixture.store,
                            startY: 120,
                            screenHeight: 900
                        )
                        .frame(width: 540, height: 260, alignment: .trailing)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            try await renderRetinaPNG(columnView, size: colSize, isDark: true, to: tempURL)
            if let img = NSImage(contentsOf: tempURL) {
                columnImages.append(img)
            }
        }

        try #require(columnImages.count == 2)

        let board = ZStack {
            LinearGradient(
                colors: [Color(hex: "#0D1528"), Color(hex: "#192647")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(spacing: 16) {
                ForEach(Array(columnImages.enumerated()), id: \.offset) { _, image in
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: colSize.width, height: colSize.height)
                }
            }
            .padding(14)
        }

        try await renderRetinaPNG(board, size: size, isDark: true, to: url)
    }
}
