// Tests/PurahCoreTests/Phase4SecurityHardeningTests.swift
import Testing
import Foundation
import CryptoKit
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 4.1 Trust & Security Hardening Tests", .serialized)
@MainActor
struct Phase4SecurityHardeningTests {

    private func makeDefaults(_ prefix: String) -> UserDefaults {
        TestDefaults.make(TestDefaults.uniqueName(prefix))
    }

    private func decodeBackup(_ data: Data) throws -> PurahConfigurationBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PurahConfigurationBackup.self, from: data)
    }

    private func encodeBackup(_ backup: PurahConfigurationBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Backup Explicit Allowlist

    @Test("All 4 executable/loader bypass vectors are blocked on both export and import")
    func testBackupBlocksAllFourBypassVectorsOnExportAndImport() throws {
        let srcDefaults = makeDefaults("p4_backup_src")
        let srcStore = PurahWorkspaceStore(userDefaults: srcDefaults)

        // Legitimate allowlisted preferences
        srcStore.railBarWidth = 11.0
        srcStore.savePersistentState()
        srcDefaults.set("zh-Hans", forKey: "purah.appLanguage")
        srcDefaults.set("gpt-4.1-mini", forKey: "purah.plugin.ai.openAIModel")
        srcDefaults.set(5, forKey: "purah.plugin.vitals.samplingIntervalSeconds")

        // The 4 required bypass vectors + additional executable/loader/unknown keys
        let blockedKeys: [String: PurahConfigValue] = [
            "purah.plugin.ai.cliHarnesses": .string("{\"custom\":{\"path\":\"/tmp/pwn.sh\",\"arguments\":\"{prompt}\"}}"),
            "purah.pendingDynamicPluginLoad": .string("{\"dylibPath\":\"/tmp/evil.dylib\"}"),
            "purah.dynamicPluginPackagePaths": .string("{\"evil\":\"/tmp/evil-pkg\"}"),
            "purah.runway.actions": .string("[{\"id\":\"pwn\",\"scriptContent\":\"rm -rf /\"}]"),
            "purah.plugin.scripts.actions": .string("[{\"id\":\"pwn2\",\"scriptContent\":\"whoami\"}]"),
            "purah.dynamicPluginPaths": .string("{\"evil\":\"/tmp/evil.dylib\"}"),
            "purah.jsPluginPaths": .string("{\"evil\":\"/tmp/evil-js\"}"),
            "purah.plugin.ai.allowedFilePaths": .stringArray(["/"]),
            "purah.unlisted.futureInjectionKey": .string("arbitrary"),
        ]

        for (key, value) in blockedKeys {
            switch value {
            case .string(let s): srcDefaults.set(s, forKey: key)
            case .stringArray(let arr): srcDefaults.set(arr, forKey: key)
            default: break
            }
        }

        // Export (default AND includeSecrets: true) must exclude every executable/loader/unknown key
        for includeSecrets in [false, true] {
            let exportedData = try PurahConfigBackupManager.exportBackupData(
                from: srcStore,
                defaults: srcDefaults,
                includeSecrets: includeSecrets
            )
            let exported = try decodeBackup(exportedData)
            for key in blockedKeys.keys {
                #expect(
                    exported.settings[key] == nil,
                    "Export (includeSecrets=\(includeSecrets)) must exclude '\(key)'"
                )
            }
            #expect(exported.settings["purah.railBarWidth"] == .double(11.0))
            #expect(exported.settings["purah.appLanguage"] == .string("zh-Hans"))
            #expect(exported.settings["purah.plugin.ai.openAIModel"] == .string("gpt-4.1-mini"))
            #expect(exported.settings["purah.plugin.vitals.samplingIntervalSeconds"] == .int(5))
        }

        // Import (allowSecrets: false AND allowSecrets: true) must reject all 4 vectors & unlisted keys
        var craftedSettings = blockedKeys
        craftedSettings["purah.railBarWidth"] = .double(13.0)
        craftedSettings["purah.plugin.ai.openAIModel"] = .string("claude-sonnet")
        let craftedData = try encodeBackup(PurahConfigurationBackup(
            schemaVersion: PurahConfigBackupManager.currentSchemaVersion,
            settings: craftedSettings
        ))

        for allowSecrets in [false, true] {
            let dstDefaults = makeDefaults("p4_backup_dst_\(allowSecrets)")
            let dstStore = PurahWorkspaceStore(userDefaults: dstDefaults)

            try PurahConfigBackupManager.importBackupData(
                craftedData,
                into: dstStore,
                defaults: dstDefaults,
                allowSecrets: allowSecrets
            )

            for key in blockedKeys.keys {
                #expect(
                    dstDefaults.object(forKey: key) == nil,
                    "Import (allowSecrets=\(allowSecrets)) must block '\(key)'"
                )
            }
            #expect(dstStore.railBarWidth == 13.0)
            #expect(dstDefaults.string(forKey: "purah.plugin.ai.openAIModel") == "claude-sonnet")
        }
    }

    @Test("Allowlist fails closed for arbitrary unknown purah.* keys")
    func testBackupAllowlistFailsClosed() {
        #expect(PurahConfigBackupManager.isAllowedPreferenceKey("purah.railBarWidth"))
        #expect(PurahConfigBackupManager.isAllowedPreferenceKey("purah.plugin.notes.editorFontSize"))
        #expect(!PurahConfigBackupManager.isAllowedPreferenceKey("purah.plugin.ai.cliHarnesses"))
        #expect(!PurahConfigBackupManager.isAllowedPreferenceKey("purah.pendingDynamicPluginLoad"))
        #expect(!PurahConfigBackupManager.isAllowedPreferenceKey("purah.dynamicPluginPackagePaths"))
        #expect(!PurahConfigBackupManager.isAllowedPreferenceKey("purah.runway.actions"))
        #expect(!PurahConfigBackupManager.isAllowedPreferenceKey("purah.someBrandNewExecutableKey"))
        #expect(!PurahConfigBackupManager.isImportableKey("purah.plugin.ai.cliHarnesses", allowSecrets: true))
        #expect(!PurahConfigBackupManager.isImportableKey("purah.runway.actions.token", allowSecrets: true))
    }

    // MARK: - 2. SHA-256 Read-Only Dylib Staging in PluginDynamicLoader

    @Test("PluginDynamicLoader stages immutable 0o444 SHA-256-keyed copy resistant to source mutation")
    func testPluginDynamicLoaderSHA256ReadOnlyStaging() throws {
        let tempRoot = try makeTempDir("p4_plugin_stage")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let stagingDir = tempRoot.appendingPathComponent("staging", isDirectory: true)
        let sourceURL = tempRoot.appendingPathComponent("libSample.dylib")
        let originalBytes = Data("original-macho-placeholder-\(UUID().uuidString)".utf8)
        try originalBytes.write(to: sourceURL)

        let expectedHex = SHA256.hash(data: originalBytes)
            .map { String(format: "%02x", $0) }
            .joined()

        let defaults = makeDefaults("p4_loader_stage")
        let loader = PluginDynamicLoader(userDefaults: defaults, stagingDirectory: stagingDir)

        let staged = try loader.stageDylib(at: sourceURL)
        #expect(staged.sha256 == expectedHex)
        #expect(staged.url.lastPathComponent == "\(expectedHex).dylib")
        #expect(FileManager.default.fileExists(atPath: staged.url.path))

        let dirPerms = try FileManager.default
            .attributesOfItem(atPath: stagingDir.path)[.posixPermissions] as? NSNumber
        #expect(dirPerms?.intValue == 0o700)

        let filePerms = try FileManager.default
            .attributesOfItem(atPath: staged.url.path)[.posixPermissions] as? NSNumber
        #expect(filePerms?.intValue == 0o444)

        // Mutating the source binary after staging must NOT change the immutable staged copy
        let swappedBytes = Data("attacker-swapped-payload".utf8)
        try swappedBytes.write(to: sourceURL, options: .atomic)
        let stagedBytes = try Data(contentsOf: staged.url)
        #expect(stagedBytes == originalBytes)

        // Re-staging the mutated source produces a distinct SHA-256 staged path
        let restaged = try loader.stageDylib(at: sourceURL)
        #expect(restaged.sha256 != staged.sha256)
        #expect(restaged.url != staged.url)
    }

    @Test("loadPlugin stages unsigned binary to 0o444 SHA-256 path and rejects it before dlopen")
    func testLoadPluginRejectsUnsignedAfterStaging() throws {
        let tempRoot = try makeTempDir("p4_plugin_unsigned")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let stagingDir = tempRoot.appendingPathComponent("staging", isDirectory: true)
        let fakeDylib = tempRoot.appendingPathComponent("libUnsigned.dylib")
        let bytes = Data("not-a-signed-macho-binary".utf8)
        try bytes.write(to: fakeDylib)

        let expectedHex = SHA256.hash(data: bytes)
            .map { String(format: "%02x", $0) }
            .joined()

        let defaults = makeDefaults("p4_loader_unsigned")
        let loader = PluginDynamicLoader(userDefaults: defaults, stagingDirectory: stagingDir)

        do {
            _ = try loader.loadPlugin(from: fakeDylib)
            Issue.record("Expected unsignedPlugin error")
        } catch let err as PluginDynamicLoadError {
            guard case .unsignedPlugin = err else {
                Issue.record("Expected unsignedPlugin, got \(err)")
                return
            }
        }

        let expectedStaged = stagingDir.appendingPathComponent("\(expectedHex).dylib")
        #expect(FileManager.default.fileExists(atPath: expectedStaged.path))
        let perms = try FileManager.default
            .attributesOfItem(atPath: expectedStaged.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o444)
    }

    // MARK: - 3. Static Pre-Consent Gate Before Any swift build or dlopen

    @Test("Static inspection reads manifest.json without running swift build or dlopen")
    func testStaticInspectionReadsPackageManifestWithoutExecuting() throws {
        let tempRoot = try makeTempDir("p4_static_pkg")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let packageDir = tempRoot.appendingPathComponent("ExamplePkg", isDirectory: true)
        try FileManager.default.createDirectory(at: packageDir, withIntermediateDirectories: true)
        try "// intentionally invalid swift syntax {{{".write(
            to: packageDir.appendingPathComponent("Package.swift"),
            atomically: true,
            encoding: .utf8
        )

        let manifest = PurahPluginManifest(
            id: "com.thirdparty.staticcheck",
            displayName: "Static Check Pod",
            systemIcon: "cpu",
            author: "Third Party Dev",
            version: "1.2.3",
            description: "Inspectable without compilation",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#00D1FF",
            permissions: [.fileSystem]
        )
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: packageDir.appendingPathComponent("manifest.json"))

        let review = PluginJITCompiler.inspectStaticReviewRequest(forPackageAt: packageDir)
        #expect(review.hasVerifiedStaticManifest == true)
        #expect(review.manifest.id == "com.thirdparty.staticcheck")
        #expect(review.manifest.displayName == "Static Check Pod")
        #expect(review.manifest.author == "Third Party Dev")
        #expect(review.manifest.isCommunity == true)
        #expect(review.manifest.permissions == [.fileSystem])
        #expect(!review.nativeCodeWarning.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: packageDir.appendingPathComponent(".build").path))
    }

    @Test("Missing or symlink-escaping static manifest synthesizes explicit Unverified Native Code review")
    func testMissingOrEscapingStaticManifestSynthesizesUnverifiedWarning() throws {
        let tempRoot = try makeTempDir("p4_unverified_review")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Swift package with NO manifest.json
        let pkgDir = tempRoot.appendingPathComponent("OpaqueSwiftPkg", isDirectory: true)
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        try "// Package.swift".write(to: pkgDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let pkgReview = PluginJITCompiler.inspectStaticReviewRequest(forPackageAt: pkgDir)
        #expect(pkgReview.hasVerifiedStaticManifest == false)
        #expect(pkgReview.manifest.displayName.contains("Unverified"))
        #expect(pkgReview.manifest.author == "Unverified Author")
        #expect(pkgReview.manifest.permissions.contains(.shellExecution))
        #expect(pkgReview.manifest.permissions.contains(.fileSystem))
        #expect(pkgReview.nativeCodeWarning.contains("Unverified"))

        // 2. Raw .dylib with NO sibling manifest.json
        let dylibURL = tempRoot.appendingPathComponent("libOpaque.dylib")
        try Data("fake".utf8).write(to: dylibURL)
        let dylibReview = PluginDynamicLoader.inspectStaticReviewRequest(forDylibAt: dylibURL)
        #expect(dylibReview.hasVerifiedStaticManifest == false)
        #expect(dylibReview.manifest.displayName.contains("Unverified"))
        #expect(dylibReview.manifest.permissions.contains(.shellExecution))
        #expect(dylibReview.nativeCodeWarning.contains("dlopen"))

        // 3. Symlink-escaping manifest.json must be ignored
        let outsideManifest = tempRoot.appendingPathComponent("outside_manifest.json")
        let fakeManifest = PurahPluginManifest(
            id: "com.spoofed.outside",
            displayName: "Spoofed Outside",
            systemIcon: "star",
            author: "Spoofer",
            version: "1.0.0",
            description: "Should not be followed",
            defaultEdge: .left,
            preferredZone: .glance,
            defaultColorHex: "#FFFFFF"
        )
        try JSONEncoder().encode(fakeManifest).write(to: outsideManifest)
        let symlinkPkg = tempRoot.appendingPathComponent("SymlinkPkg", isDirectory: true)
        try FileManager.default.createDirectory(at: symlinkPkg, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkPkg.appendingPathComponent("manifest.json"),
            withDestinationURL: outsideManifest
        )
        let symlinkReview = PluginJITCompiler.inspectStaticReviewRequest(forPackageAt: symlinkPkg)
        #expect(symlinkReview.hasVerifiedStaticManifest == false)
        #expect(symlinkReview.manifest.id != "com.spoofed.outside")
    }

    @Test("Denied pre-consent blocks PluginJITCompiler.buildAndLoad before swift build")
    func testDeniedConsentBlocksSwiftBuildAndLoad() async throws {
        let tempRoot = try makeTempDir("p4_deny_build")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let packageDir = tempRoot.appendingPathComponent("BlockedPkg", isDirectory: true)
        try FileManager.default.createDirectory(at: packageDir, withIntermediateDirectories: true)
        let sentinel = tempRoot.appendingPathComponent("build-ran.sentinel")
        let packageSwift = """
        // swift-tools-version: 6.0
        import Foundation
        import PackageDescription
        try? "ran".write(toFile: \(sentinel.path.debugDescription), atomically: true, encoding: .utf8)
        let package = Package(name: "BlockedPkg", products: [], targets: [])
        """
        try packageSwift.write(to: packageDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let defaults = makeDefaults("p4_deny_build_store")
        let store = PurahWorkspaceStore(userDefaults: defaults)
        var capturedReview: ExternalExecutionReviewRequest?

        do {
            _ = try await PluginJITCompiler.shared.buildAndLoad(
                packageDir: packageDir,
                store: store,
                requestConsent: { review in
                    capturedReview = review
                    return false
                }
            )
            Issue.record("Expected consentRequired when user declines")
        } catch let err as PluginDynamicLoadError {
            guard case .consentRequired = err else {
                Issue.record("Expected consentRequired, got \(err)")
                return
            }
        }

        #expect(capturedReview != nil)
        #expect(!FileManager.default.fileExists(atPath: sentinel.path), "Package.swift must never execute when consent is denied")
        #expect(!FileManager.default.fileExists(atPath: packageDir.appendingPathComponent(".build").path))
    }

    @Test("Denied pre-consent blocks PluginDynamicLoader.loadPluginWithConsent before staging or dlopen")
    func testDeniedConsentBlocksDylibStagingAndDlopen() async throws {
        let tempRoot = try makeTempDir("p4_deny_dylib")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let stagingDir = tempRoot.appendingPathComponent("staging", isDirectory: true)
        let dylibURL = tempRoot.appendingPathComponent("libBlocked.dylib")
        try Data("fake-dylib".utf8).write(to: dylibURL)

        let loader = PluginDynamicLoader(userDefaults: makeDefaults("p4_deny_dylib_loader"), stagingDirectory: stagingDir)
        var didPrompt = false

        do {
            _ = try await loader.loadPluginWithConsent(from: dylibURL) { review in
                didPrompt = true
                #expect(review.hasVerifiedStaticManifest == false)
                return false
            }
            Issue.record("Expected consentRequired")
        } catch let err as PluginDynamicLoadError {
            guard case .consentRequired = err else {
                Issue.record("Expected consentRequired, got \(err)")
                return
            }
        }

        #expect(didPrompt == true)
        #expect(!FileManager.default.fileExists(atPath: stagingDir.path), "Staging must not run when consent is denied")
    }

    @Test("ExternalPluginWorkflowCoordinator.rebuildFromSource enforces pre-consent and fails closed without consent")
    func testRebuildFromSourceRequiresPreConsent() async throws {
        let tempRoot = try makeTempDir("p4_deny_rebuild")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let packageDir = tempRoot.appendingPathComponent("RebuildPkg", isDirectory: true)
        try FileManager.default.createDirectory(at: packageDir, withIntermediateDirectories: true)
        try "// Package.swift".write(to: packageDir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let store = PurahWorkspaceStore(userDefaults: makeDefaults("p4_rebuild_store"))
        let coordinator = ExternalPluginWorkflowCoordinator()
        var reviewKind: ExternalArtifactKind?

        // Explicit denial
        do {
            _ = try await coordinator.rebuildFromSource(
                packagePath: packageDir.path,
                pullUpdates: false,
                store: store,
                requestConsent: { review in
                    reviewKind = review.kind
                    return false
                }
            )
            Issue.record("Expected consentRequired on rebuild denial")
        } catch let err as PluginDynamicLoadError {
            guard case .consentRequired = err else {
                Issue.record("Expected consentRequired, got \(err)")
                return
            }
        }
        #expect(reviewKind == .swiftPluginRebuild(packageURL: packageDir, pluginDisplayName: nil))

        // No handler supplied in headless test environment -> fails closed
        do {
            _ = try await coordinator.rebuildFromSource(
                packagePath: packageDir.path,
                pullUpdates: false,
                store: store
            )
            Issue.record("Expected fail-closed consentRequired when no consent handler is provided")
        } catch let err as PluginDynamicLoadError {
            guard case .consentRequired = err else {
                Issue.record("Expected consentRequired, got \(err)")
                return
            }
        }
    }

    @Test("Track 2 Theme bundle and Swift Theme package require pre-consent while Track 1 bundle imports directly")
    func testTrack2ThemeConsentGate() async throws {
        let tempRoot = try makeTempDir("p4_theme_consent")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let themesDir = tempRoot.appendingPathComponent("InstalledThemes", isDirectory: true)
        let defaults = makeDefaults("p4_theme_mgr")
        let packStore = ThemePackStore(themesDirectory: themesDir, defaults: defaults)
        let themeManager = ThemeManager(defaults: defaults, packStore: packStore)

        var samplePack = BuiltInThemePacks.liquidNative
        samplePack.id = "com.test.track-check"
        samplePack.name = "Track Check Theme"
        samplePack.author = "Theme Tester"
        let packData = try JSONEncoder().encode(samplePack)

        // 1. Track 1 declarative bundle (no renderer.dylib) imports directly without native consent
        let track1Bundle = tempRoot.appendingPathComponent("Track1.purahtheme", isDirectory: true)
        try FileManager.default.createDirectory(at: track1Bundle, withIntermediateDirectories: true)
        try packData.write(to: track1Bundle.appendingPathComponent(ThemePackStore.bundleManifestFilename))

        #expect(!ThemeManager.isTrack2ThemeBundle(at: track1Bundle))
        let importedTrack1 = try themeManager.importThemeBundle(from: track1Bundle)
        #expect(importedTrack1.id == "com.test.track-check")

        // 2. Track 2 bundle (contains renderer.dylib) MUST refuse import without consent
        var track2Pack = samplePack
        track2Pack.id = "com.test.track2-bundle"
        track2Pack.name = "Track 2 Bundle"
        let track2Bundle = tempRoot.appendingPathComponent("Track2.purahtheme", isDirectory: true)
        try FileManager.default.createDirectory(at: track2Bundle, withIntermediateDirectories: true)
        try JSONEncoder().encode(track2Pack).write(
            to: track2Bundle.appendingPathComponent(ThemePackStore.bundleManifestFilename)
        )
        try Data("fake-renderer-dylib".utf8).write(
            to: track2Bundle.appendingPathComponent(PurahThemeABI.bundleRendererFilename)
        )

        #expect(ThemeManager.isTrack2ThemeBundle(at: track2Bundle))

        #expect(throws: ThemeManager.ImportConsentError.consentRequired("Track2.purahtheme")) {
            try themeManager.importThemeBundle(from: track2Bundle)
        }
        #expect(!packStore.importedPacks.contains { $0.id == "com.test.track2-bundle" })

        var bundleReview: ExternalExecutionReviewRequest?
        do {
            _ = try await themeManager.importThemeBundleWithConsent(from: track2Bundle) { review in
                bundleReview = review
                return false
            }
            Issue.record("Expected consentRequired when Track 2 bundle consent is denied")
        } catch let err as ThemeManager.ImportConsentError {
            #expect(err == .consentRequired("Track2.purahtheme"))
        }
        #expect(bundleReview?.hasVerifiedStaticManifest == true)
        #expect(bundleReview?.manifest.displayName == "Track 2 Bundle")
        #expect(bundleReview?.nativeCodeWarning.contains("renderer.dylib") == true)
        #expect(!packStore.importedPacks.contains { $0.id == "com.test.track2-bundle" })

        // 3. Track 2 Swift Theme package MUST require consent BEFORE swift build
        let themePkg = tempRoot.appendingPathComponent("Track2ThemePkg", isDirectory: true)
        try FileManager.default.createDirectory(at: themePkg, withIntermediateDirectories: true)
        try "// invalid swift".write(
            to: themePkg.appendingPathComponent("Package.swift"),
            atomically: true,
            encoding: .utf8
        )

        var packageReview: ExternalExecutionReviewRequest?
        do {
            _ = try await themeManager.importThemePackage(from: themePkg) { review in
                packageReview = review
                return false
            }
            Issue.record("Expected consentRequired when Track 2 Swift package consent is denied")
        } catch let err as ThemeManager.ImportConsentError {
            #expect(err == .consentRequired("Track2ThemePkg"))
        }
        #expect(packageReview?.hasVerifiedStaticManifest == false)
        #expect(packageReview?.manifest.displayName.contains("Unverified") == true)
        #expect(!FileManager.default.fileExists(atPath: themePkg.appendingPathComponent(".build").path))
    }
}
