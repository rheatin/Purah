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

    private static func swiftSources(under relativePath: String) throws -> [(url: URL, codeOnly: String)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        var results: [(URL, String)] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let raw = try String(contentsOf: fileURL, encoding: .utf8)
            let codeOnly = raw
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            results.append((fileURL, codeOnly))
        }
        try #require(!results.isEmpty, "Expected Swift sources under \(root.path)")
        return results
    }

    @Test("Built-in plugins and drawer panels never bypass PurahSurfaceTokens with system materials")
    func testBuiltInPluginsAndPanelsAvoidSystemMaterialShortcuts() throws {
        let forbiddenMaterials = [
            ".ultraThinMaterial",
            ".regularMaterial",
            ".thinMaterial",
            ".thickMaterial"
        ]
        let pluginFiles = try Self.swiftSources(under: "Sources/PurahUI/Plugins/BuiltIn")
        let panelFiles = try Self.swiftSources(under: "Sources/PurahUI/DrawerPanels")
        for (url, codeOnly) in pluginFiles + panelFiles {
            for material in forbiddenMaterials {
                #expect(
                    !codeOnly.contains(material),
                    "\(url.lastPathComponent) must not hardcode \(material); use PurahSurfaceTokens / .liquidDrawerBackground"
                )
            }
        }
    }

    @Test("Zero legacy chained large neumorphic outer shadows remain in PurahUI or Examples")
    func testZeroChainedNeumorphicOuterShadows() throws {
        let legacyRegex = try NSRegularExpression(
            pattern: #"isNeumorphic[^\n]*(4\.5|5\.0|5\.5|6\.0)|radius:\s*(5\.5|6\.0)\b"#
        )
        let uiFiles = try Self.swiftSources(under: "Sources/PurahUI")
        let exampleFiles = try Self.swiftSources(under: "Examples")
        for (url, codeOnly) in uiFiles + exampleFiles {
            let range = NSRange(codeOnly.startIndex..<codeOnly.endIndex, in: codeOnly)
            let matches = legacyRegex.numberOfMatches(in: codeOnly, range: range)
            #expect(
                matches == 0,
                "\(url.lastPathComponent) still contains legacy chained neumorphic outer shadow radius; use PurahNeumorphicSeatedShadowBackground"
            )
        }
    }

    @Test("Settings and Permissions pages never branch on legacy palette.style == .native")
    func testSettingsAndPermissionsZeroLegacyNativeStyleBranching() throws {
        let settingsFiles = try Self.swiftSources(under: "Sources/PurahUI/Settings")
        let permissionFiles = try Self.swiftSources(under: "Sources/PurahUI/Permissions")
        for (url, codeOnly) in settingsFiles + permissionFiles {
            #expect(
                !codeOnly.contains("palette.style == .native"),
                "\(url.lastPathComponent) must not branch on legacy palette.style == .native; use PurahSurfaceTokens"
            )
        }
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
