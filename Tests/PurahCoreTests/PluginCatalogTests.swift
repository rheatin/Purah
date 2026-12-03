// Tests/PurahCoreTests/PluginCatalogTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

/// The remote catalog is an index, not a payload. These tests pin the two
/// properties that make that safe: a remote entry can never shadow a built-in,
/// and a catalog row without a code reference is never offered as installable.
@MainActor
@Suite("Plugin Catalog")
struct PluginCatalogTests {

    private func manifest(
        id: String,
        name: String = "Test Plugin",
        downloadUrl: String? = "https://example.com/p.dylib"
    ) -> PurahPluginManifest {
        PurahPluginManifest(
            id: id,
            displayName: name,
            systemIcon: "puzzlepiece",
            author: "Tester",
            version: "1.0.0",
            description: "A test plugin",
            defaultEdge: .right,
            preferredZone: .goldenAction,
            defaultColorHex: "#123456",
            isCommunity: true,
            downloadUrl: downloadUrl
        )
    }

    private func isolatedService() -> PluginCatalogService {
        PluginCatalogService(
            provider: nil,
            userDefaults: TestDefaults.make(TestDefaults.uniqueName("test_catalog"))
        )
    }

    private func theme(
        id: String,
        name: String = "Theme",
        downloadUrl: String? = "https://example.com/theme.purahtheme"
    ) -> PurahThemeCatalogEntry {
        PurahThemeCatalogEntry(
            id: id, name: name, author: "Tester", version: "1.0.0", summary: "Test theme",
            downloadUrl: downloadUrl,
            previewSwatches: ["#101010", "#202020", "#303030", "#404040", "#505050"],
            supportedAppearances: ["dark", "light"], podAccentPolicy: .perPod, tags: ["test"]
        )
    }

    @Test("A catalog decodes from its wire shape")
    func testDecode() throws {
        let json = """
        {
          "schemaVersion": 1,
          "plugins": [
            {
              "id": "com.example.zen",
              "displayName": "Zen Counter",
              "systemIcon": "circle.dashed",
              "author": "Example",
              "version": "1.2.0",
              "description": "Counts down",
              "defaultEdge": "right",
              "preferredZone": "goldenAction",
              "ergonomicWeight": 30,
              "minLengthRatio": 0.12,
              "defaultColorHex": "#00D1FF",
              "defaultDrawerWidth": 300,
              "category": "Lightweight",
              "permissions": [],
              "tags": ["timer"],
              "isCommunity": true,
              "downloadUrl": "https://example.com/zen.dylib"
            }
          ]
        }
        """
        let catalog = try PluginCatalogService.decode(Data(json.utf8))

        #expect(catalog.schemaVersion == 1)
        #expect(catalog.entries.count == 1)
        #expect(catalog.entries[0].id == "com.example.zen")
        #expect(catalog.entries[0].defaultEdge == .right)
        #expect(catalog.entries[0].downloadUrl == "https://example.com/zen.dylib")
    }

    @Test("Malformed JSON surfaces as a readable error")
    func testMalformed() {
        #expect(throws: PluginCatalogError.self) {
            try PluginCatalogService.decode(Data("{ not json".utf8))
        }
    }

    @Test("An entry with no download target is not installable")
    func testMissingDownloadUrl() {
        let catalog = PurahPluginCatalog(entries: [
            manifest(id: "a", downloadUrl: "https://example.com/a.dylib"),
            manifest(id: "b", downloadUrl: nil),
            manifest(id: "c", downloadUrl: "")
        ])

        #expect(catalog.installableEntries.map(\.id) == ["a"])
    }

    @Test("Duplicate ids collapse to the first entry")
    func testDeduplication() {
        let catalog = PurahPluginCatalog(entries: [
            manifest(id: "dup", name: "First"),
            manifest(id: "dup", name: "Second"),
            manifest(id: "other")
        ])

        let deduped = catalog.deduplicated()
        #expect(deduped.entries.count == 2)
        #expect(deduped.entries.first?.displayName == "First")
    }

    @Test("A remote entry can never shadow a built-in id")
    func testRemoteCannotShadowBuiltIn() {
        let store = PurahWorkspaceStore(
            userDefaults: TestDefaults.make("test_catalog_shadow")
        )
        let market = PluginMarketManager(store: store)
        let builtInCount = market.availableCatalog.count

        market.applyRemoteCatalog([
            manifest(id: "vitals", name: "Hijacked Vitals"),
            manifest(id: "com.example.new")
        ])

        let vitals = market.availableCatalog.first { $0.id == "vitals" }
        #expect(vitals?.displayName == "Vitals",
                "A remote entry must not replace a built-in plugin's identity")
        #expect(market.availableCatalog.contains { $0.id == "com.example.new" })
        #expect(market.availableCatalog.count == builtInCount + 1)
    }

    @Test("Remote entries append after built-ins so grid order is stable")
    func testRemoteAppendsAfterBuiltIns() {
        let store = PurahWorkspaceStore(
            userDefaults: TestDefaults.make("test_catalog_order")
        )
        let market = PluginMarketManager(store: store)
        let builtInIds = market.builtInCatalog.map(\.id)

        market.applyRemoteCatalog([manifest(id: "com.example.zzz")])

        #expect(Array(market.availableCatalog.prefix(builtInIds.count)).map(\.id) == builtInIds)
        #expect(market.availableCatalog.last?.id == "com.example.zzz")
    }

    @Test("Resetting the catalog drops remote entries and keeps built-ins")
    func testReset() {
        let store = PurahWorkspaceStore(
            userDefaults: TestDefaults.make("test_catalog_reset")
        )
        let market = PluginMarketManager(store: store)
        market.applyRemoteCatalog([manifest(id: "com.example.temp")])
        #expect(market.availableCatalog.contains { $0.id == "com.example.temp" })

        market.resetToBuiltInCatalog()

        #expect(!market.availableCatalog.contains { $0.id == "com.example.temp" })
        #expect(market.availableCatalog.count == market.builtInCatalog.count)
    }

    @Test("A service with no provider never fetches and stays idle")
    func testNoProviderStaysIdle() async {
        let service = isolatedService()
        #expect(!service.hasRemoteSource)

        await service.refresh(force: true)

        #expect(service.state == .idle)
        #expect(service.remoteEntries.isEmpty)
    }

    @Test("A successful fetch populates and caches the entries")
    func testFetchAndCache() async throws {
        let defaults = TestDefaults.make("test_catalog_cache")
        let payload = PurahPluginCatalog(entries: [manifest(id: "com.example.cached")])
        let data = try JSONEncoder().encode(payload)
        let service = PluginCatalogService(
            provider: StubProvider(data: data),
            userDefaults: defaults
        )

        await service.refresh()

        #expect(service.state == .loaded(entryCount: 1))
        #expect(service.remoteEntries.map(\.id) == ["com.example.cached"])

        // A second launch restores from cache without touching the network.
        let relaunched = PluginCatalogService(provider: nil, userDefaults: defaults)
        #expect(relaunched.remoteEntries.map(\.id) == ["com.example.cached"])
        #expect(relaunched.lastRefresh != nil)
    }

    @Test("A failed fetch keeps the last known catalog instead of emptying it")
    func testFailureKeepsCache() async throws {
        let defaults = TestDefaults.make("test_catalog_fail")
        let payload = PurahPluginCatalog(entries: [manifest(id: "com.example.keep")])
        let seeded = PluginCatalogService(
            provider: StubProvider(data: try JSONEncoder().encode(payload)),
            userDefaults: defaults
        )
        await seeded.refresh()

        let failing = PluginCatalogService(
            provider: StubProvider(error: PluginCatalogError.network("offline")),
            userDefaults: defaults
        )
        await failing.refresh(force: true)

        guard case .failed = failing.state else {
            Issue.record("Expected a failed state, got \(failing.state)")
            return
        }
        #expect(failing.remoteEntries.map(\.id) == ["com.example.keep"],
                "An offline refresh must not wipe the catalog the user already has")
    }

    /// The shipped example is the schema's living documentation. If it ever
    /// stops decoding, the wire format changed and the doc is wrong.
    @Test("The example catalog decodes and is installable")
    func testExampleCatalogIsValid() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Examples/catalog.json")
        let data = try Data(contentsOf: url)

        let catalog = try PluginCatalogService.decode(data)

        #expect(catalog.schemaVersion == 1)
        #expect(!catalog.entries.isEmpty)
        #expect(catalog.installableEntries.count == catalog.entries.count,
                "Every entry in the shipped catalog must name a download target")
        #expect(Set(catalog.entries.map(\.id)).count == catalog.entries.count,
                "The shipped catalog must not contain duplicate ids")
        #expect(!catalog.themes.isEmpty)
        #expect(catalog.installableThemeEntries.count == catalog.themes.count)
        #expect(catalog.deduplicatedThemes().count == catalog.themes.count)
        #expect(catalog.themes.allSatisfy { !BuiltInThemePacks.builtInIDs.contains($0.id) })
    }

    @Test("Theme catalog entries decode and plugin-only catalogs remain valid")
    func testThemeCatalogDecode() throws {
        let catalog = PurahPluginCatalog(
            entries: [],
            themes: [theme(id: "com.example.theme")]
        )
        let data = try JSONEncoder().encode(catalog)
        let decoded = try PluginCatalogService.decode(data)
        #expect(decoded.themes.map(\.id) == ["com.example.theme"])

        let legacy = #"{"schemaVersion":1,"plugins":[]}"#
        let decodedLegacy = try PluginCatalogService.decode(Data(legacy.utf8))
        #expect(decodedLegacy.themes.isEmpty)
    }

    @Test("A malformed theme entry is skipped without failing the catalog")
    func testLossyThemeEntry() throws {
        let malformedName = 42
        let json = """
        {
          "schemaVersion": 1,
          "plugins": [],
          "themes": [
            {"id": "bad.theme", "name": \(malformedName), "previewSwatches": [], "supportedAppearances": [], "podAccentPolicy": "perPod", "tags": []},
            {"id": "good.theme", "name": "Good Theme", "downloadUrl": "https://example.com/good.purahtheme", "previewSwatches": [], "supportedAppearances": [], "podAccentPolicy": "perPod", "tags": []}
          ]
        }
        """
        let catalog = try PluginCatalogService.decode(Data(json.utf8))
        #expect(catalog.themes.map(\.id) == ["good.theme"])
    }

    @Test("A wrong-typed themes container preserves plugin decoding")
    func testWrongTypedThemesContainerDoesNotFailCatalog() throws {
        let json = """
        {
          "schemaVersion": 1,
          "plugins": [],
          "themes": {}
        }
        """
        let catalog = try PluginCatalogService.decode(Data(json.utf8))
        #expect(catalog.entries.isEmpty)
        #expect(catalog.themes.isEmpty)
    }

    @Test("Themes deduplicate and require a download URL")
    func testThemeInstallabilityAndDeduplication() {
        let catalog = PurahPluginCatalog(
            entries: [],
            themes: [
                theme(id: "duplicate", name: "First"),
                theme(id: "duplicate", name: "Second"),
                theme(id: "missing-download", downloadUrl: nil),
                theme(id: "blank-download", downloadUrl: "")
            ]
        )
        #expect(catalog.deduplicatedThemes().count == 3)
        #expect(catalog.installableThemeEntries.map(\.id) == ["duplicate"])
    }

    @Test("Remote themes cannot shadow built-ins and cache/fail softly")
    func testRemoteThemeCachingAndFailureSoftness() async throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_catalog_cache"))
        let payload = PurahPluginCatalog(
            entries: [manifest(id: "com.example.plugin")],
            themes: [
                theme(id: "com.example.remote-theme", name: "Remote"),
                theme(id: "liquid-native", name: "Shadow")
            ]
        )
        let seeded = PluginCatalogService(provider: StubProvider(data: try JSONEncoder().encode(payload)), userDefaults: defaults)
        await seeded.refresh()

        #expect(seeded.remoteEntries.map(\.id) == ["com.example.plugin"])
        #expect(seeded.remoteThemes.map(\.id) == ["com.example.remote-theme"])

        let relaunched = PluginCatalogService(provider: nil, userDefaults: defaults)
        #expect(relaunched.remoteThemes.map(\.id) == ["com.example.remote-theme"])

        let failing = PluginCatalogService(provider: StubProvider(error: PluginCatalogError.network("offline")), userDefaults: defaults)
        await failing.refresh(force: true)
        guard case .failed = failing.state else {
            Issue.record("Expected failed refresh state")
            return
        }
        #expect(failing.remoteThemes.map(\.id) == ["com.example.remote-theme"])
    }

    @Test("Official Purah-Market catalog URL is configured, decodes sha256, and admits migrated official themes")
    func testPurahMarketCatalogWiringAndMigratedThemes() async throws {
        let url = try #require(PluginCatalogService.catalogURL)
        #expect(url.absoluteString == "https://raw.githubusercontent.com/rheatin/Purah-Market/main/catalog.json")
        #expect(ReleaseMirror.candidates(for: url).count > 1)

        let rawJSON = """
        {
          "schemaVersion": 1,
          "plugins": [],
          "themes": [
            {
              "id": "obsidian-mono",
              "name": "Obsidian Mono",
              "downloadUrl": "https://raw.githubusercontent.com/rheatin/Purah-Market/main/themes/obsidian-mono.purahtheme",
              "sha256": "37687b3c1075e1116c463649f1449b13c54bdcb9bb8d9f415d6a9a03bcb46e83",
              "previewSwatches": ["#07080B"],
              "supportedAppearances": ["dark", "light"],
              "podAccentPolicy": "monochrome",
              "tags": ["official"]
            },
            {
              "id": "daylight-paper",
              "name": "Daylight Paper",
              "downloadUrl": "https://raw.githubusercontent.com/rheatin/Purah-Market/main/themes/daylight-paper.purahtheme",
              "sha256": "9530914b7f8448eda6dd750ebfc120fb10ec89adb91f26c076c9a7f345406af2",
              "previewSwatches": ["#FAF7F0"],
              "supportedAppearances": ["dark", "light"],
              "podAccentPolicy": "perPod",
              "tags": ["official"]
            },
            {
              "id": "tactile-studio",
              "name": "Tactile Studio",
              "downloadUrl": "https://raw.githubusercontent.com/rheatin/Purah-Market/main/themes/tactile-studio.purahtheme",
              "sha256": "2e5d71c9c8490c8b7b0964d08ac91948f29f78423f6f19351452d97ce96bd512",
              "previewSwatches": ["#20242A"],
              "supportedAppearances": ["dark", "light"],
              "podAccentPolicy": "perPod",
              "tags": ["official"]
            },
            {
              "id": "sheikah-slate",
              "name": "Shadow Sheikah",
              "downloadUrl": "https://example.com/sheikah.purahtheme",
              "previewSwatches": [],
              "supportedAppearances": ["dark", "light"],
              "podAccentPolicy": "perPod",
              "tags": []
            }
          ]
        }
        """
        let defaults = TestDefaults.make(TestDefaults.uniqueName("purah_market_official"))
        let service = PluginCatalogService(provider: StubProvider(data: Data(rawJSON.utf8)), userDefaults: defaults)
        await service.refresh()

        #expect(service.remoteThemes.map(\.id) == ["obsidian-mono", "daylight-paper", "tactile-studio"])
        #expect(service.remoteThemes.first?.sha256 == "37687b3c1075e1116c463649f1449b13c54bdcb9bb8d9f415d6a9a03bcb46e83")
    }
}

private struct StubProvider: PluginCatalogProviding {
    let result: Result<Data, Error>

    init(data: Data) { self.result = .success(data) }
    init(error: Error) { self.result = .failure(error) }

    func fetchCatalog() async throws -> Data {
        try result.get()
    }
}
