import AppKit
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Purah Themed Dropdown Rendering")
@MainActor
struct PurahThemedDropdownRenderTests {
    private static var shouldCapture: Bool {
        ProcessInfo.processInfo.environment["PURAH_CAPTURE_DROPDOWN"] == "1"
    }

    private func outputDirectory() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/dropdown-acceptance", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Expanded panel renders rows over an opaque themed surface")
    func expandedPanelRendersRows() throws {
        guard Self.shouldCapture else { return }

        let dir = try outputDirectory()
        let cases: [(name: String, pack: PurahThemePack, scheme: ColorScheme)] = [
            ("liquid-dark", BuiltInThemePacks.liquidNative, .dark),
            ("liquid-light", BuiltInThemePacks.liquidNative, .light),
            ("tactile-dark", BuiltInThemePacks.tactileStudio, .dark),
            ("sheikah-dark", BuiltInThemePacks.sheikahSlate, .dark)
        ]

        for item in cases {
            let tokens = PurahSurfaceTokens(themePack: item.pack, colorScheme: item.scheme)
            let size = CGSize(width: 300, height: 220)
            let view = ZStack(alignment: .topLeading) {
                Color(red: 0.86, green: 0.12, blue: 0.58)
                PurahDropdown(
                    entries: [
                        .item(PurahDropdownItem(
                            id: "openai",
                            title: "OpenAI",
                            systemImage: "network",
                            isSelected: true
                        )),
                        .separator("providers"),
                        .item(PurahDropdownItem(
                            id: "anthropic",
                            title: "Anthropic",
                            systemImage: "sparkles"
                        )),
                        .item(PurahDropdownItem(
                            id: "local",
                            title: "Local Model",
                            systemImage: "desktopcomputer"
                        ))
                    ],
                    presentation: .inline(),
                    panelWidth: 220,
                    panelMaxHeight: 240,
                    triggerHeight: 28,
                    startsExpanded: true,
                    tokensOverride: tokens
                ) {
                    Text("Provider")
                        .font(tokens.bodyFont(size: 10, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(tokens.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .padding(20)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, item.scheme)

            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: item.scheme == .dark ? .darkAqua : .aqua)
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            hosting.layoutSubtreeIfNeeded()

            let scale: CGFloat = 2
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int((size.width * scale).rounded()),
                pixelsHigh: Int((size.height * scale).rounded()),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            bitmap.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

            // The panel starts 30pt below the top-leading trigger and is at
            // least four fixed rows tall. Every pixel in that band should be
            // panel, not the magenta backdrop behind it.
            var panelPixels = 0
            var magentaPixels = 0
            for y in Int(56 * scale)..<Int(116 * scale) {
                for x in Int(24 * scale)..<Int(236 * scale) {
                    guard let color = bitmap.colorAt(x: x, y: y)?
                        .usingColorSpace(.deviceRGB) else { continue }
                    panelPixels += 1
                    if color.redComponent > 0.7,
                       color.blueComponent > 0.4,
                       color.greenComponent < 0.35 {
                        magentaPixels += 1
                    }
                }
            }
            let magentaShare = Double(magentaPixels) / Double(max(panelPixels, 1))
            #expect(magentaShare < 0.05, "\(item.name) panel leaked the backdrop: \(magentaShare)")

            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("\(item.name).png"), options: .atomic)
        }
    }
}
