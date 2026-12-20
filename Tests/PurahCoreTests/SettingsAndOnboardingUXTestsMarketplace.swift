// Tests/PurahCoreTests/SettingsAndOnboardingUXTestsMarketplace.swift
import Foundation
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Settings and Onboarding UX Tests — Marketplace & Diagnostics", .serialized)
@MainActor
struct SettingsAndOnboardingUXTestsMarketplace {

    // MARK: - Helpers

    private func sampleManifest(
        id: String,
        displayName: String,
        author: String = "Project Purah",
        description: String = "Sample pod",
        tags: [String] = [],
        isCommunity: Bool = false,
        permissions: [PluginPermission] = [],
        unsupportedPermissions: [String] = [],
        usesAI: Bool = false,
        allowedDomains: [String]? = nil,
        allowedURLSchemes: [String]? = nil
    ) -> PurahPluginManifest {
        var manifest = PurahPluginManifest(
            id: id,
            displayName: displayName,
            systemIcon: "puzzlepiece.extension",
            author: author,
            version: "1.0.0",
            description: description,
            defaultEdge: .left,
            preferredZone: .goldenAction,
            defaultColorHex: "#00D1FF",
            permissions: permissions,
            tags: tags,
            isCommunity: isCommunity
        )
        manifest.unsupportedPermissions = unsupportedPermissions
        manifest.usesAI = usesAI
        manifest.allowedDomains = allowedDomains
        manifest.allowedURLSchemes = allowedURLSchemes
        return manifest
    }

    // MARK: - 1. Marketplace Catalog Filter & Counts

    @Test("MarketplaceCatalogFilter filters by bucket, search query, and tracks live counts")
    func testMarketplaceCatalogFilterPods() {
        let manifests = [
            sampleManifest(id: "core.notes", displayName: "Quick Notes", tags: ["markdown", "writing"]),
            sampleManifest(id: "core.vitals", displayName: "Vitals", tags: ["cpu", "battery"]),
            sampleManifest(
                id: "com.acme.weather",
                displayName: "Weather Beacon",
                author: "Acme Labs",
                description: "Ambient forecast on the edge rail",
                tags: ["weather"],
                isCommunity: true
            ),
        ]
        let installed: Set<String> = ["core.notes"]

        let allResult = MarketplaceCatalogFilter.filterPods(
            manifests,
            query: "",
            filter: .all,
            isInstalled: { installed.contains($0) }
        )
        #expect(allResult.totalCount == 3)
        #expect(allResult.installedCount == 1)
        #expect(allResult.availableCount == 2)
        #expect(allResult.communityCount == 1)
        #expect(allResult.filtered.count == 3)
        #expect(!allResult.hasActiveFilter)
        #expect(allResult.count(for: .all) == 3)
        #expect(allResult.count(for: .installed) == 1)
        #expect(allResult.count(for: .available) == 2)
        #expect(allResult.count(for: .community) == 1)

        let installedResult = MarketplaceCatalogFilter.filterPods(
            manifests,
            query: "",
            filter: .installed,
            isInstalled: { installed.contains($0) }
        )
        #expect(installedResult.filtered.map(\.id) == ["core.notes"])
        #expect(installedResult.hasActiveFilter)

        let availableByTag = MarketplaceCatalogFilter.filterPods(
            manifests,
            query: "  battery  ",
            filter: .available,
            isInstalled: { installed.contains($0) }
        )
        #expect(availableByTag.filtered.map(\.id) == ["core.vitals"])

        let communityByAuthor = MarketplaceCatalogFilter.filterPods(
            manifests,
            query: "acme",
            filter: .community,
            isInstalled: { installed.contains($0) }
        )
        #expect(communityByAuthor.filtered.map(\.id) == ["com.acme.weather"])

        #expect(MarketplaceCatalogFilter.visiblePodFilters(communityCount: 0) == [.all, .installed, .available])
        #expect(MarketplaceCatalogFilter.visiblePodFilters(communityCount: 2) == [.all, .installed, .available, .community])

        let themeCounts = MarketplaceCatalogFilter.countThemes(
            builtIn: 2,
            imported: 1,
            remote: 0,
            totalBuiltIn: 4,
            totalImported: 1,
            totalRemote: 3
        )
        #expect(themeCounts.matched == 3)
        #expect(themeCounts.total == 8)
    }

    // MARK: - 2. Git Plugin URL Validation

    @Test("GitPluginURLValidator classifies HTTPS, SSH, unsupported schemes, and malformed inputs")
    func testGitPluginURLValidator() {
        #expect(GitPluginURLValidator.validate("   ") == .empty)

        if case .valid(let url, let slug) = GitPluginURLValidator.validate("https://github.com/rheatin/purah-weather.git") {
            #expect(url.host == "github.com")
            #expect(slug == "rheatin/purah-weather")
        } else {
            Issue.record("Expected valid HTTPS Git URL")
        }

        if case .valid(_, let slug) = GitPluginURLValidator.validate("git@github.com:rheatin/purah-weather.git") {
            #expect(slug == "rheatin/purah-weather")
        } else {
            Issue.record("Expected valid SSH SCP-style Git URL")
        }

        #expect(
            GitPluginURLValidator.validate("file:///Users/demo/plugin")
                == .invalid(.unsupportedScheme)
        )
        #expect(
            GitPluginURLValidator.validate("https://github.com/only-one-segment")
                == .invalid(.malformed)
        )
        #expect(
            GitPluginURLValidator.validate("https://github.com/org/repo with spaces")
                == .invalid(.malformed)
        )
    }

    // MARK: - 3. Security Review Risk Summary

    @Test("SecurityReviewRiskSummary accurately classifies sandboxed, elevated, and native code plugins")
    func testSecurityReviewRiskSummary() {
        let pureUI = sampleManifest(id: "ui.only", displayName: "Pure UI")
        let sandboxedSummary = SecurityReviewRiskSummary(manifest: pureUI, hasNativeCodeWarning: false)
        #expect(sandboxedSummary.tier == .sandboxed)
        #expect(sandboxedSummary.isStrictlySandboxed)
        #expect(sandboxedSummary.capabilityCount == 0)
        #expect(sandboxedSummary.shieldIcon == "checkmark.shield.fill")

        let networkAndAI = sampleManifest(
            id: "js.network",
            displayName: "Weather AI",
            unsupportedPermissions: ["future.api"],
            usesAI: true,
            allowedDomains: ["api.weather.gov", "  "],
            allowedURLSchemes: ["slack"]
        )
        let elevatedSummary = SecurityReviewRiskSummary(manifest: networkAndAI, hasNativeCodeWarning: false)
        #expect(elevatedSummary.tier == .elevated)
        #expect(!elevatedSummary.isStrictlySandboxed)
        #expect(elevatedSummary.allowedDomains == ["api.weather.gov"])
        #expect(elevatedSummary.allowedURLSchemes == ["slack"])
        #expect(elevatedSummary.unsupportedPermissions == ["future.api"])
        #expect(elevatedSummary.usesAI)
        #expect(elevatedSummary.capabilityCount == 4)

        let nativeSummary = SecurityReviewRiskSummary(manifest: pureUI, hasNativeCodeWarning: true)
        #expect(nativeSummary.tier == .nativeCode)
        #expect(!nativeSummary.isStrictlySandboxed)
        #expect(nativeSummary.shieldIcon == "exclamationmark.shield.fill")
    }

    // MARK: - 4. Scaffold & Theme JSON Paste Validators

    @Test("PluginScaffoldValidator separates blocking field errors from non-blocking symbol hints")
    func testPluginScaffoldValidator() {
        let valid = PluginScaffoldValidator.validate(
            displayName: "Focus Timer",
            pluginId: "com.acme.focus-timer",
            colorHex: "#00D1FF",
            symbolName: "bolt.fill",
            isKnownSymbol: { $0 == "bolt.fill" }
        )
        #expect(valid.canGenerate)
        #expect(valid.primaryIssue == nil)

        let unknownSymbol = PluginScaffoldValidator.validate(
            displayName: "Focus Timer",
            pluginId: "com.acme.focus-timer",
            colorHex: "#00D1FFFF",
            symbolName: "not.a.real.symbol",
            isKnownSymbol: { _ in false }
        )
        #expect(unknownSymbol.canGenerate)
        #expect(unknownSymbol.primaryIssue == .unknownSymbol)

        let badId = PluginScaffoldValidator.validate(
            displayName: "Focus Timer",
            pluginId: "com..bad id",
            colorHex: "#00D1FF",
            symbolName: "bolt.fill",
            isKnownSymbol: { _ in true }
        )
        #expect(!badId.canGenerate)
        #expect(badId.primaryIssue == .invalidPluginId)

        let badHex = PluginScaffoldValidator.validate(
            displayName: "Focus Timer",
            pluginId: "com.acme.focus",
            colorHex: "#ZZZZ",
            symbolName: "bolt.fill",
            isKnownSymbol: { _ in true }
        )
        #expect(!badHex.canGenerate)
        #expect(badHex.primaryIssue == .invalidColorHex)
    }

    @Test("ThemeJSONPasteValidator distinguishes empty, valid, missing fields, and invalid JSON")
    func testThemeJSONPasteValidator() {
        #expect(ThemeJSONPasteValidator.validate("  \n ") == .empty)
        #expect(!ThemeJSONPasteValidator.validate("").canImport)

        let validJSON = """
        {
          "id": "custom.amber",
          "name": "Amber Dusk",
          "author": "Studio",
          "version": "1.2.0"
        }
        """
        let validResult = ThemeJSONPasteValidator.validate(validJSON)
        #expect(validResult.canImport)
        if case .valid(let preview) = validResult {
            #expect(preview.id == "custom.amber")
            #expect(preview.summaryLine == "Amber Dusk · v1.2.0 · Studio")
        } else {
            Issue.record("Expected valid ThemeJSONPreviewSummary")
        }

        #expect(
            ThemeJSONPasteValidator.validate(#"{"id": "only-id"}"#)
                == .missingRequiredFields
        )

        if case .invalidJSON(let message) = ThemeJSONPasteValidator.validate("{not json") {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected invalidJSON error")
        }
    }

    // MARK: - 5. Plugin Console Filter Summary

    @Test("PluginConsoleFilterSummary distinguishes truly empty from filtered-empty states")
    func testPluginConsoleFilterSummary() {
        let console = PluginDiagnosticConsole(maxEventsPerPlugin: 20)
        let emptySummary = PluginConsoleFilterSummary(
            allEvents: console.events(),
            matchingEvents: console.events(),
            selectedPluginId: nil,
            hasLevelFilter: false,
            searchQuery: ""
        )
        #expect(!emptySummary.isFilteredEmpty)
        #expect(emptySummary.countBadgeText == "0")

        console.record(pluginId: "alpha", level: .info, source: "bridge", message: "Connected")
        console.record(pluginId: "alpha", level: .warning, source: "abi", message: "Slow decode")
        console.record(pluginId: "beta", level: .error, source: "runtime", message: "Unhandled throw")

        let allEvents = console.events()
        let filteredNone = console.events(for: "alpha", minimumLevel: .error, searchQuery: "")
        let filteredSummary = PluginConsoleFilterSummary(
            allEvents: allEvents,
            matchingEvents: filteredNone,
            selectedPluginId: "alpha",
            hasLevelFilter: true,
            searchQuery: ""
        )
        #expect(filteredSummary.totalCount == 3)
        #expect(filteredSummary.matchingCount == 0)
        #expect(filteredSummary.hiddenCount == 3)
        #expect(filteredSummary.errorCount == 1)
        #expect(filteredSummary.warningCount == 1)
        #expect(filteredSummary.isFilteredEmpty)
        #expect(filteredSummary.countBadgeText == "0 / 3")
    }

    // MARK: - 6. Plugin Storage Display Model

    @Test("PluginStorageDisplayModel sorts by size or name, pins leftovers last, and computes shares")
    func testPluginStorageDisplayModel() {
        let rows = [
            PluginStorageRowDescriptor(id: "notes", name: "Notes", assetsBytes: 0, dataBytes: 1_000, cacheBytes: 500, isLeftovers: false),
            PluginStorageRowDescriptor(id: "empty", name: "Calendar", assetsBytes: 0, dataBytes: 0, cacheBytes: 0, isLeftovers: false),
            PluginStorageRowDescriptor(id: "clipboard", name: "Clipboard", assetsBytes: 0, dataBytes: 2_000, cacheBytes: 1_000, isLeftovers: false),
            PluginStorageRowDescriptor(id: "leftovers", name: "Leftovers", assetsBytes: 0, dataBytes: 4_000, cacheBytes: 0, isLeftovers: true),
        ]

        let bySize = PluginStorageDisplayModel.organize(rows, sortOrder: .sizeDescending, nonEmptyOnly: false)
        #expect(bySize.orderedIDs == ["clipboard", "notes", "empty", "leftovers"])
        #expect(bySize.reclaimableCacheBytes == 1_500)
        #expect((bySize.shareByID["clipboard"] ?? 0) > (bySize.shareByID["notes"] ?? 0))
        #expect(bySize.shareByID["empty"] == 0)

        let nonEmptyByName = PluginStorageDisplayModel.organize(rows, sortOrder: .nameAscending, nonEmptyOnly: true)
        #expect(nonEmptyByName.orderedIDs == ["clipboard", "notes", "leftovers"])
    }

    // MARK: - 7. Diagnostic Trace Filter

    @Test("DiagnosticTraceFilter filters by level and search query and reports hidden counts")
    func testDiagnosticTraceFilter() {
        let entries = [
            DiagnosticLogEntry(level: .info, category: "Kernel", message: "Boot complete"),
            DiagnosticLogEntry(level: .warning, category: "Rail", message: "Capacity compressed"),
            DiagnosticLogEntry(level: .error, category: "Plugin", message: "Worker timeout"),
        ]

        let warningsPlus = DiagnosticTraceFilter.filter(entries, levelFilter: .warnings, searchQuery: "")
        #expect(warningsPlus.entries.count == 2)
        #expect(warningsPlus.errorCount == 1)
        #expect(warningsPlus.warningCount == 1)
        #expect(warningsPlus.countBadgeText == "2 / 3")
        #expect(!warningsPlus.isFilteredEmpty)

        let noMatch = DiagnosticTraceFilter.filter(entries, levelFilter: .errors, searchQuery: "rail")
        #expect(noMatch.entries.isEmpty)
        #expect(noMatch.isFilteredEmpty)
        #expect(noMatch.hiddenCount == 3)

        let byCategory = DiagnosticTraceFilter.filter(entries, levelFilter: .all, searchQuery: "plugin")
        #expect(byCategory.entries.count == 1)
        #expect(byCategory.entries.first?.category == "Plugin")
    }

    // MARK: - 8. Isolated View Instantiation & SettingsUXCopy Fallback

    @Test("Marketplace and Diagnostic views instantiate cleanly with isolated stores and temp roots")
    func testIsolatedViewsAndCopyFallback() throws {
        let suite = TestDefaults.uniqueName("market_diag_ux")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-market-diag-ux-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let roots = PluginStorageRoots(
            pluginsBase: tempRoot.appendingPathComponent("Plugins", isDirectory: true),
            clipboard: tempRoot.appendingPathComponent("Clipboard", isDirectory: true),
            vitals: tempRoot.appendingPathComponent("Vitals", isDirectory: true)
        )

        _ = PluginMarketplaceView(store: store)
        _ = PluginConsoleView(console: PluginDiagnosticConsole(maxEventsPerPlugin: 10), onClose: {})
        _ = PluginStorageInspectorView(roots: roots, store: store)
        _ = DiagnosticReportView(store: store, storageRoots: roots)
        _ = PluginConfigureModalView(
            pluginId: "core.notes",
            store: store,
            palette: ThemeManager.shared.palette,
            onDismiss: {}
        )
        _ = SecurityConfirmationSheet(
            manifest: sampleManifest(id: "com.test.pod", displayName: "Test Pod"),
            palette: ThemeManager.shared.palette,
            onConfirm: {},
            onCancel: {}
        )

        let previousLanguage = LocalizationManager.shared.currentLanguage
        defer { LocalizationManager.shared.currentLanguage = previousLanguage }
        LocalizationManager.shared.currentLanguage = .english
        #expect(SettingsUXCopy.text("marketplace.filter.clear", "Clear Filters") == "Clear Filters")
        #expect(
            SettingsUXCopy.format("marketplace.results.themesSummary", "Showing %@ of %@ themes", "2", "5")
                == "Showing 2 of 5 themes"
        )
        LocalizationManager.shared.currentLanguage = .chinese
        #expect(SettingsUXCopy.text("marketplace.filter.clear", "Clear Filters") == "清除筛选")
    }
}
