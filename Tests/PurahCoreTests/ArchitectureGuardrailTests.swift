// Tests/PurahCoreTests/ArchitectureGuardrailTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

/// Executable architectural & hygiene guardrails promoted out of prose rules.
///
/// Every rule in this suite replaces a formerly unstructured instruction in
/// `AGENTS.md` with a deterministic build/test assertion enforced on every PR.
@Suite("Architecture Guardrails")
struct ArchitectureGuardrailTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PurahCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private static func swiftSources(under relativePath: String) throws -> [(url: URL, codeOnly: String)] {
        let root = Self.repoRoot.appendingPathComponent(relativePath, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        var results: [(URL, String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let raw = try String(contentsOf: url, encoding: .utf8)
            let codeOnly = raw
                .components(separatedBy: .newlines)
                .filter {
                    let trimmed = $0.trimmingCharacters(in: .whitespaces)
                    return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("///")
                }
                .joined(separator: "\n")
            results.append((url, codeOnly))
        }
        try #require(!results.isEmpty, "Expected Swift files under \(relativePath)")
        return results
    }

    /// Returns each `PurahDropdown(...)` argument list by walking balanced
    /// parentheses, so a call can be asserted as a unit.
    private static func dropdownCalls(in text: String) -> [String] {
        var calls: [String] = []
        var searchStart = text.startIndex
        while let start = text.range(of: "PurahDropdown(", range: searchStart..<text.endIndex) {
            var index = start.upperBound
            var depth = 1
            while index < text.endIndex, depth > 0 {
                switch text[index] {
                case "(": depth += 1
                case ")": depth -= 1
                default: break
                }
                index = text.index(after: index)
            }
            calls.append(String(text[start.lowerBound..<index]))
            searchStart = index
        }
        return calls
    }

    private static func typeBody(named name: String, in raw: String) throws -> String {
        let start = try #require(raw.range(of: "struct \(name)"))
        let remainder = raw[start.upperBound...]
        let end = remainder.range(of: "\nstruct ")?.lowerBound ?? raw.endIndex
        return String(raw[start.lowerBound..<end])
    }

    @Test("Drawer dropdowns expand inside the drawer and never open a popover window")
    func testDrawerDropdownsStayInsideDrawer() throws {
        var sections: [(name: String, calls: [String])] = []

        for (url, codeOnly) in try Self.swiftSources(under: "Sources/PurahUI/DrawerPanels") {
            sections.append((url.lastPathComponent, Self.dropdownCalls(in: codeOnly)))
        }

        let notesURL = Self.repoRoot.appendingPathComponent("Sources/PurahUI/Plugins/BuiltIn/QuickNotesPlugin.swift")
        let notesRaw = try String(contentsOf: notesURL, encoding: .utf8)
        for name in ["NotesHeaderNoteMenu", "NoteTagDotButton"] {
            let body = try Self.typeBody(named: name, in: notesRaw)
            sections.append((name, Self.dropdownCalls(in: body)))
        }

        var checked = 0
        for section in sections {
            for call in section.calls {
                checked += 1
                #expect(
                    call.contains("presentation: .inline"),
                    "\(section.name) must expand its dropdown inside the drawer; a popover window escapes the rail's hit region and collapses the drawer"
                )
                #expect(
                    !call.contains(".popover"),
                    "\(section.name) must not use a popover for a drawer dropdown; expand it inward instead"
                )
            }
        }
        #expect(checked >= 6, "Expected to guard all drawer dropdown call sites; found \(checked)")
    }

    @Test("PurahUI never branches on built-in theme IDs for visual decisions")
    func testZeroThemeIDBranchingInPurahUI() throws {
        let themeFiles = try Self.swiftSources(under: "Sources/PurahUI/Theme")
        let builtInIDs = ["liquid-native", "sheikah-slate", "daylight-paper", "tactile-studio", "obsidian-mono"]
        for (url, codeOnly) in themeFiles {
            for id in builtInIDs {
                #expect(
                    !codeOnly.contains("\"\(id)\""),
                    "\(url.lastPathComponent) must not branch on theme ID \"\(id)\"; declare usesSystemSemanticPalette, surfaceSpec, or renderer capabilities"
                )
            }
        }

        let uiFiles = try Self.swiftSources(under: "Sources/PurahUI")
        let branchPatterns = [
            "themeId == \"",
            "activeThemePackId == \"",
            "activeThemePack.id == \""
        ]
        for (url, codeOnly) in uiFiles {
            for pattern in branchPatterns {
                #expect(
                    !codeOnly.contains(pattern),
                    "\(url.lastPathComponent) branches on theme identity (\(pattern)); use PurahSurfaceTokens instead"
                )
            }
        }
    }

    @Test("Rail, alert, wave, and theme chrome never use TimelineView")
    func testZeroTimelineViewInAlwaysMountedRailAndThemeSurfaces() throws {
        let guardedDirs = [
            "Sources/PurahUI/AmbientViews",
            "Sources/PurahUI/Theme",
            "Sources/PurahUI/Common"
        ]
        for dir in guardedDirs {
            for (url, codeOnly) in try Self.swiftSources(under: dir) {
                #expect(
                    !codeOnly.contains("TimelineView("),
                    "\(url.lastPathComponent) must not use TimelineView in always-mounted rail/theme/alert chrome; use Core Animation or CADisplayLink"
                )
            }
        }
    }

    @Test("Settings and PurahUI never use system ColorPicker (use PurahColorPickerField)")
    func testZeroSystemColorPickerInPurahUI() throws {
        for (url, codeOnly) in try Self.swiftSources(under: "Sources/PurahUI") {
            #expect(
                !codeOnly.contains("ColorPicker("),
                "\(url.lastPathComponent) must use PurahColorPickerField instead of system ColorPicker"
            )
        }
    }

    @Test("CADisplayLink never retains self directly (weak proxy required)")
    func testZeroDirectSelfDisplayLinkRetainCycle() throws {
        let regex = try NSRegularExpression(pattern: #"CADisplayLink\s*\(\s*target:\s*self\b"#)
        for (url, codeOnly) in try Self.swiftSources(under: "Sources/PurahUI") {
            let range = NSRange(codeOnly.startIndex..<codeOnly.endIndex, in: codeOnly)
            #expect(
                regex.numberOfMatches(in: codeOnly, range: range) == 0,
                "\(url.lastPathComponent) creates CADisplayLink(target: self), causing a retain cycle; use a weak proxy"
            )
        }
    }

    @Test("External Plugin SDK copies in Sources and Examples remain byte-for-byte identical")
    func testExternalPluginSDKByteParity() throws {
        let canonical = Self.repoRoot.appendingPathComponent("Sources/PurahUI/Resources/PurahExternalPluginSDK.swift")
        let exampleCopy = Self.repoRoot.appendingPathComponent("Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExternalPluginSDK.swift")
        let canonicalData = try Data(contentsOf: canonical)
        let exampleData = try Data(contentsOf: exampleCopy)
        #expect(
            canonicalData == exampleData,
            "Examples/PurahExamplePlugin/.../PurahExternalPluginSDK.swift drifted from Sources/PurahUI/Resources/PurahExternalPluginSDK.swift"
        )
    }

    @Test("Examples/PurahExamplePlugin uses PurahCStringPool instead of NSString.utf8String")
    func testExamplePluginUsesCStringPool() throws {
        let file = Self.repoRoot.appendingPathComponent("Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let codeOnly = raw
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(!codeOnly.contains(".utf8String"), "PurahExamplePlugin.swift must use PurahCStringPool.internStatic / .toCString() instead of NSString.utf8String")
    }

    @Test("Info.plist declares LSUIElement and NSLocalNetworkUsageDescription")
    func testInfoPlistRequiredPrivacyAndAccessoryKeys() throws {
        let plistURL = Self.repoRoot.appendingPathComponent("Sources/PurahApp/Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        #expect(plist["LSUIElement"] as? Bool == true)
        let localNet = plist["NSLocalNetworkUsageDescription"] as? String ?? ""
        #expect(!localNet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test("Purah.entitlements declares required hardened-runtime TCC and dynamic plugin entitlements")
    func testEntitlementsCoverTCCAndDynamicPluginLoading() throws {
        let entURL = Self.repoRoot.appendingPathComponent("Sources/PurahApp/Resources/Purah.entitlements")
        let data = try Data(contentsOf: entURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        #expect(plist["com.apple.security.personal-information.calendars"] as? Bool == true)
        #expect(plist["com.apple.security.device.audio-input"] as? Bool == true)
        #expect(plist["com.apple.security.cs.disable-library-validation"] as? Bool == true)
    }

    @Test("AmbientRailWindow observes per-edge alerting instead of global isAnyRailAlerting")
    func testAmbientRailWindowObservesPerEdgeAlerting() throws {
        let file = Self.repoRoot.appendingPathComponent("Sources/PurahApp/WindowControllers/AmbientRailWindow.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let codeOnly = raw
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(codeOnly.contains("isAnyRailAlerting(on:"))
        let globalRegex = try NSRegularExpression(pattern: #"isAnyRailAlerting\b(?!\()"#)
        let range = NSRange(codeOnly.startIndex..<codeOnly.endIndex, in: codeOnly)
        #expect(
            globalRegex.numberOfMatches(in: codeOnly, range: range) == 0,
            "AmbientRailWindow must observe per-edge isAnyRailAlerting(on: edge), never global isAnyRailAlerting"
        )
    }

    @Test("HardwareVitalsService per-process loop avoids Foundation URL.deletingLastPathComponent()")
    func testVitalsProcessWalkAvoidsFoundationURLParser() throws {
        let file = Self.repoRoot.appendingPathComponent("Sources/PurahCore/Services/HardwareVitalsService.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let codeOnly = raw
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(!codeOnly.contains("deletingLastPathComponent()"))
    }

    @Test("ZshSuggestionIntegration never emits italic in region_highlight")
    func testZshHighlightAvoidsUnsupportedItalicAttribute() throws {
        let file = Self.repoRoot.appendingPathComponent("Sources/PurahCore/Services/ZshSuggestionIntegration.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let codeLines = raw
            .components(separatedBy: .newlines)
            .filter {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("#")
            }
        let hasItalicHighlight = codeLines.contains { $0.contains("region_highlight") && $0.contains("italic") }
        #expect(!hasItalicHighlight, "zsh 5.9 zle silently drops italic in region_highlight; use bold+underline")
    }

    @Test("All 10 built-in plugin manifests use concise single-word display names")
    func testBuiltInPluginDisplayNamesAreSingleWord() {
        #expect(PurahPluginManifest.builtInCatalog.count == 10)
        for manifest in PurahPluginManifest.builtInCatalog {
            #expect(!manifest.displayName.isEmpty)
            let hasWhitespace = manifest.displayName.contains(where: \.isWhitespace)
            #expect(
                !hasWhitespace,
                "Built-in plugin \(manifest.id) displayName '\(manifest.displayName)' must be a single word"
            )
        }
    }

    @Test("BuiltInThemePacks exposes exactly 4 built-in packs with explicit surfaceSpecs and unique IDs")
    func testBuiltInThemePackContract() {
        let packs = BuiltInThemePacks.all
        #expect(packs.count == 4)
        #expect(BuiltInThemePacks.builtInIDs == Set(packs.map(\.id)))
        #expect(BuiltInThemePacks.builtInIDs.count == packs.count)
        for pack in packs {
            #expect(pack.isBuiltIn)
            #expect(pack.surfaceSpec != nil, "\(pack.id) must declare explicit surfaceSpec")
        }
    }

    @Test("PurahSettingToggleRow provides both accessibility labelling and a hover tooltip by default")
    func testPurahSettingToggleRowWiresAccessibilityAndTooltip() throws {
        let file = Self.repoRoot.appendingPathComponent("Sources/PurahUI/Common/PurahSettingsControls.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let start = try #require(raw.range(of: "public struct PurahSettingToggleRow"))
        let end = try #require(raw.range(of: "public struct PurahSettingPillPickerRow"))
        let section = String(raw[start.lowerBound..<end.lowerBound])
        #expect(section.contains(".purahRowAccessibility("), "PurahSettingToggleRow must wire accessibility labels")
        #expect(section.contains(".help("), "PurahSettingToggleRow must wire hover tooltips")
    }

    @Test("Updater dialog uses theme controls instead of system accent controls")
    func testUpdaterDialogUsesThemeControls() throws {
        let file = Self.repoRoot.appendingPathComponent("Sources/PurahUI/Updater/AppUpdateDialogView.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let codeOnly = raw
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        #expect(!codeOnly.contains(".buttonStyle(.borderedProminent)"),
                "Updater must not use the system blue prominent button; use TactileKeycapButtonStyle with theme tokens")
        #expect(!codeOnly.contains(".toggleStyle(.checkbox)"),
                "Updater must not use the system checkbox; use PurahCheckboxToggleStyle")
        #expect(!codeOnly.contains(".foregroundColor(.accentColor)"),
                "Updater must resolve accent ink through PurahSurfaceTokens")
        #expect(codeOnly.contains("PurahCheckboxToggleStyle("))
        #expect(codeOnly.contains("TactileKeycapButtonStyle"))
    }

    @Test("Built-in plugin views do not add new hardcoded >=4pt corner radius literals (use PurahSurfaceTokens / PurahSettingsControls)")
    func testBuiltInPluginsCornerLiteralRatchet() throws {
        let regex = try NSRegularExpression(
            pattern: #"(\.cornerRadius\(|cornerRadius:\s*)(4|5|6|7|8|9|1[0-9]|2[0-9])\b"#
        )
        let matches = try Self.swiftSources(under: "Sources/PurahUI/Plugins/BuiltIn").reduce(0) { total, item in
            let range = NSRange(item.codeOnly.startIndex..<item.codeOnly.endIndex, in: item.codeOnly)
            return total + regex.numberOfMatches(in: item.codeOnly, range: range)
        }
        // Zero: every built-in plugin view now takes its radii from the active
        // theme's geometry, so a new literal is a regression rather than debt.
        #expect(
            matches == 0,
            "Hardcoded >=4pt corner radius literal detected in Sources/PurahUI/Plugins/BuiltIn (found \(matches)); use tokens.geometry.cardRadius / controlRadius or a Capsule"
        )
    }

    @Test("No new test suites mutate UserDefaults.standard directly (use isolated TestDefaults)")
    func testNoNewTestsMutateStandardUserDefaults() throws {
        // Only this file, which must contain the pattern to describe it.
        let allowedLegacyFiles: Set<String> = [
            "ArchitectureGuardrailTests.swift"
        ]
        let regex = try NSRegularExpression(pattern: #"UserDefaults\.standard\.(set|removeObject)\("#)
        var offenders: [String] = []
        for (url, codeOnly) in try Self.swiftSources(under: "Tests/PurahCoreTests") {
            let name = url.lastPathComponent
            if allowedLegacyFiles.contains(name) { continue }
            let range = NSRange(codeOnly.startIndex..<codeOnly.endIndex, in: codeOnly)
            if regex.numberOfMatches(in: codeOnly, range: range) > 0 {
                offenders.append(name)
            }
        }
        #expect(
            offenders.isEmpty,
            "Tests must use isolated TestDefaults instead of mutating UserDefaults.standard: \(offenders.sorted())"
        )
    }

    @Test("No test files instantiate bare PurahWorkspaceStore() or LocalizationManager() without isolated defaults")
    func testNoBareUnisolatedStoreCallsInTests() throws {
        // Explicit test-infrastructure files that reference the pattern or are
        // concurrently isolated in a parallel branch (`MultiDisplayTests.swift`).
        let allowedFiles: Set<String> = [
            "ArchitectureGuardrailTests.swift",
            "MultiDisplayTests.swift"
        ]
        let regex = try NSRegularExpression(pattern: #"\b(PurahWorkspaceStore|LocalizationManager)\s*\(\s*\)"#)
        var offenders: [String] = []
        for (url, codeOnly) in try Self.swiftSources(under: "Tests/PurahCoreTests") {
            let name = url.lastPathComponent
            if allowedFiles.contains(name) { continue }
            let range = NSRange(codeOnly.startIndex..<codeOnly.endIndex, in: codeOnly)
            if regex.numberOfMatches(in: codeOnly, range: range) > 0 {
                offenders.append(name)
            }
        }
        #expect(
            offenders.isEmpty,
            "Tests must inject isolated TestDefaults (e.g. TestDefaults.makeWorkspaceStore(...) / PurahWorkspaceStore(userDefaults:)) instead of bare PurahWorkspaceStore() or LocalizationManager(): \(offenders.sorted())"
        )
    }

    @Test("DynamicABIPodPlugin never calls layoutSubtreeIfNeeded on nested plugin NSHostingViews")
    func testDynamicPluginHostAvoidsReentrantSubtreeLayout() throws {
        let file = Self.repoRoot.appendingPathComponent("Sources/PurahUI/Plugins/DynamicABIPodPlugin.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let codeOnly = raw
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(
            !codeOnly.contains("layoutSubtreeIfNeeded("),
            "DynamicABIPodPlugin must not call layoutSubtreeIfNeeded() on hosted plugin views (causes re-entrant AttributeGraph SIGABRT inside NSHostingView layout/sizeThatFits)"
        )
    }

    @Test("External pod decomposition state stays @Observable so display-mode toggles update immediately")
    func testExternalDecomposedStatesIsNotObservationIgnored() throws {
        let file = Self.repoRoot.appendingPathComponent("Sources/PurahCore/Store/PurahWorkspaceStore.swift")
        let raw = try String(contentsOf: file, encoding: .utf8)
        let lines = raw.components(separatedBy: .newlines)
        let matching = lines.filter { $0.contains("var externalDecomposedStates") }
        #expect(!matching.isEmpty)
        for line in matching {
            #expect(
                !line.contains("@ObservationIgnored"),
                "externalDecomposedStates must remain observable so Rail Display Mode toggles update settings and rail immediately"
            )
        }
    }
}
