import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahUI

@Suite("Theme Token Hygiene")
struct ThemeTokenHygieneTests {
    private static func drawerPanelSources() throws -> [String] {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahUI/DrawerPanels", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        let sources = try files
            .filter { $0.pathExtension == "swift" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
        try #require(!sources.isEmpty, "Expected Swift drawer panel sources under \(directory.path)")
        return sources
    }

    @Test("Drawer panels keep raw color construction below the budget")
    func testDrawerPanelRawColorBudget() throws {
        let occurrences = try Self.drawerPanelSources().reduce(0) {
            $0 + $1.components(separatedBy: "Color(hex:").count - 1
        }
        #expect(occurrences <= 28)
    }

    @Test("Drawer panels never hardcode design: .rounded overrides")
    func testDrawerPanelZeroHardcodedRoundedDesign() throws {
        let occurrences = try Self.drawerPanelSources().reduce(0) {
            $0 + $1.components(separatedBy: "design: .rounded").count - 1
        }
        #expect(occurrences == 0)
    }

    @Test("Drawer panels route >=4pt card and control radii through theme geometry tokens")
    func testDrawerPanelZeroHardcodedControlOrCardCornerLiterals() throws {
        let regex = try NSRegularExpression(
            pattern: #"(\.cornerRadius\(|cornerRadius:\s*)(4|5|6|7|8|9|1[0-9]|2[0-9])\b"#
        )
        let matches = try Self.drawerPanelSources().reduce(0) { total, source in
            let range = NSRange(source.startIndex..<source.endIndex, in: source)
            return total + regex.numberOfMatches(in: source, range: range)
        }
        #expect(matches == 0)
    }

    @Test("Liquid drawer backdrop never stacks SwiftUI .glassEffect on borderless NSPanel drawers")
    func testLiquidGlassModifierAvoidsDualBackdropOverwrite() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahUI/Theme/LiquidGlassModifier.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let codeOnly = source
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(!codeOnly.contains(".glassEffect("), "SwiftUI .glassEffect on borderless nonactivating NSPanel drops blur on frame #1 and overwrites lower NSVisualEffectView")
    }

    @Test("Active behind-window blur backdrop preserves alpha=1.0, active state, and click-through across color schemes")
    @MainActor
    func testActiveBlurBackdropInvariants() {
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let view = PurahActiveBlurBackdropView.makeConfiguredView(colorScheme: scheme)
            #expect(view.blendingMode == .behindWindow)
            #expect(view.state == .active)
            #expect(view.material == .hudWindow)
            #expect(view.alphaValue == 1.0, "alphaValue < 1.0 on NSVisualEffectView leaks unblurred text")
            #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil, "Backdrop must never block click-through")
            let expectedName: NSAppearance.Name = (scheme == .dark) ? .darkAqua : .aqua
            #expect(view.appearance?.name == expectedName)
        }
    }
}
