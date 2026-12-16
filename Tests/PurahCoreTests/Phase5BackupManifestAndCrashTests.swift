// Tests/PurahCoreTests/Phase5BackupManifestAndCrashTests.swift
import Testing
import Foundation
import AppKit
import CryptoKit
@testable import PurahCore
@testable import PurahApp

// MARK: - 1. Corrupt-Pod Quarantine Persistence Tests

@Suite("Phase 5.4 Persistence Quarantine Tests")
@MainActor
struct PersistenceQuarantineTests {

    @Test("Partial pod corruption quarantines raw bytes to purah.pods.corrupt while keeping valid pods")
    func testPartialPodCorruptionTriggersQuarantineAndKeepsValidPods() throws {
        let suite = TestDefaults.uniqueName("p5_partial_corrupt_pods")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let validPod = SlotPod(
            id: "notes",
            name: "Quick Notes",
            systemIcon: "note.text",
            edge: .left,
            range: .init(start: 0.1, length: 0.25),
            ambientStyle: .progressTimeline,
            preferredZone: .glance,
            ergonomicWeight: 30,
            isEnabled: true
        )
        let validJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(validPod))
        let corruptEntry: [String: Any] = [
            "id": "broken_pod",
            "name": 99999, // wrong type for String -> decode fails
            "edge": "invalid_edge_value"
        ]
        let mixedPayload = try JSONSerialization.data(withJSONObject: [validJSON, corruptEntry])
        defaults.set(mixedPayload, forKey: "purah.pods")

        // Verify decodeSavedPods returns both valid pods AND droppedCount > 0
        let decoded = PurahWorkspaceStore.decodeSavedPods(from: mixedPayload)
        #expect(decoded.pods?.map(\.id) == ["notes"])
        #expect(decoded.droppedCount == 1)

        // Loading store must quarantine the raw payload AND preserve the valid pod
        let store = PurahWorkspaceStore(userDefaults: defaults)
        #expect(defaults.data(forKey: "purah.pods.corrupt") == mixedPayload)
        let restoredNotes = try #require(store.pods.first(where: { $0.id == "notes" }))
        #expect(restoredNotes.isEnabled == true)
        #expect(restoredNotes.edge == .left)

        // A subsequent save overwrites `purah.pods`, while `purah.pods.corrupt` stays intact
        store.savePersistentState()
        #expect(defaults.data(forKey: "purah.pods.corrupt") == mixedPayload)
        #expect(defaults.data(forKey: "purah.pods") != mixedPayload)
    }

    @Test("Total pod corruption quarantines raw bytes and valid pods never write purah.pods.corrupt")
    func testTotalCorruptionAndCleanPodsQuarantineBehavior() throws {
        let suiteCorrupt = TestDefaults.uniqueName("p5_total_corrupt_pods")
        let defaultsCorrupt = TestDefaults.make(suiteCorrupt)
        defer { defaultsCorrupt.removePersistentDomain(forName: suiteCorrupt) }

        let allBad = Data(#"[{"id":123},{"bad":true}]"#.utf8)
        defaultsCorrupt.set(allBad, forKey: "purah.pods")
        _ = PurahWorkspaceStore(userDefaults: defaultsCorrupt)
        #expect(defaultsCorrupt.data(forKey: "purah.pods.corrupt") == allBad)

        let suiteClean = TestDefaults.uniqueName("p5_clean_pods")
        let defaultsClean = TestDefaults.make(suiteClean)
        defer { defaultsClean.removePersistentDomain(forName: suiteClean) }

        let validData = try JSONEncoder().encode(PurahWorkspaceStore.defaultPods())
        defaultsClean.set(validData, forKey: "purah.pods")
        _ = PurahWorkspaceStore(userDefaults: defaultsClean)
        #expect(defaultsClean.data(forKey: "purah.pods.corrupt") == nil)
    }
}

// MARK: - 2. Portable `.purahbackup` Archive Tests

@Suite("Phase 5.4 Portable Backup Archive Tests")
@MainActor
struct PortableBackupArchiveTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Round-trip .purahbackup export and clean-slate restore with file-backed content and hooks")
    func testPortableArchiveRoundTripAndCleanSlateRestore() throws {
        let tempRoot = try makeTempDir("p5_portable_roundtrip")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let srcSupport = tempRoot.appendingPathComponent("SrcSupport", isDirectory: true)
        let dstSupport = tempRoot.appendingPathComponent("DstSupport", isDirectory: true)
        let archiveURL = tempRoot.appendingPathComponent("workspace.purahbackup")

        let srcSuite = TestDefaults.uniqueName("p5_archive_src")
        let srcDefaults = TestDefaults.make(srcSuite)
        defer { srcDefaults.removePersistentDomain(forName: srcSuite) }
        let srcStore = PurahWorkspaceStore(userDefaults: srcDefaults)

        // Configure preferences on source store
        srcStore.railBarWidth = 11.5
        srcStore.setCustomPodWidth(470.0, forPodId: "notes")
        for idx in srcStore.pods.indices where srcStore.pods[idx].id == "terminal" {
            srcStore.pods[idx].isEnabled = false
        }
        srcDefaults.set("zh-Hans", forKey: "purah.appLanguage")
        srcDefaults.set("gpt-4.1", forKey: "purah.plugin.ai.openAIModel")
        srcStore.savePersistentState()

        // Seed Notes data + asset
        let notesDataDir = srcSupport.appendingPathComponent("Plugins/notes/data", isDirectory: true)
        let notesAssetsDir = srcSupport.appendingPathComponent("Plugins/notes/assets", isDirectory: true)
        try FileManager.default.createDirectory(at: notesDataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: notesAssetsDir, withIntermediateDirectories: true)
        let noteIndexPayload = Data(#"[{"id":"note-1","title":"Portable Note"}]"#.utf8)
        try noteIndexPayload.write(to: notesDataDir.appendingPathComponent("index.json"))
        try Data("png-bytes".utf8).write(to: notesAssetsDir.appendingPathComponent("diagram.png"))

        // Seed Drop Shelf metadata
        let shelfDataDir = srcSupport.appendingPathComponent("Plugins/shelf/data", isDirectory: true)
        try FileManager.default.createDirectory(at: shelfDataDir, withIntermediateDirectories: true)
        let shelfPayload = Data(#"[{"id":"shelf-1","name":"Spec.pdf"}]"#.utf8)
        try shelfPayload.write(to: shelfDataDir.appendingPathComponent("index.json"))

        // Seed Clipboard favorites (1 favorite text with asset + 1 favorite image + 1 non-favorite)
        let clipMetaDir = srcSupport.appendingPathComponent("Clipboard/metadata", isDirectory: true)
        let clipAssetsDir = srcSupport.appendingPathComponent("Clipboard/assets", isDirectory: true)
        let clipImagesDir = srcSupport.appendingPathComponent("Clipboard/images", isDirectory: true)
        let clipThumbsDir = srcSupport.appendingPathComponent("Clipboard/thumbnails", isDirectory: true)
        for dir in [clipMetaDir, clipAssetsDir, clipImagesDir, clipThumbsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("huge favorite text body".utf8).write(to: clipAssetsDir.appendingPathComponent("text_fav1.txt"))
        let srcImgURL = clipImagesDir.appendingPathComponent("fav_img.png")
        let srcThumbURL = clipThumbsDir.appendingPathComponent("fav_thumb.png")
        try Data("image-data".utf8).write(to: srcImgURL)
        try Data("thumb-data".utf8).write(to: srcThumbURL)

        let favText = ClipboardItem(
            id: "fav-text",
            type: .text("preview..."),
            isFavorite: true,
            textAssetFileName: "text_fav1.txt"
        )
        let favImage = ClipboardItem(
            id: "fav-img",
            type: .image(
                filePath: srcImgURL.path,
                thumbnailPath: srcThumbURL.path,
                pixelWidth: 100,
                pixelHeight: 80,
                byteSize: 10
            ),
            isFavorite: true
        )
        let regularItem = ClipboardItem(
            id: "non-fav",
            type: .text("ephemeral clip"),
            isFavorite: false
        )
        try JSONEncoder().encode([favText, favImage, regularItem])
            .write(to: clipMetaDir.appendingPathComponent("index.json"))

        // Seed Script Runway actions (executable body must NOT be exported/restored by default!)
        let scripts = [
            ScriptActionItem(
                id: "script-1",
                name: "Build Project",
                systemIcon: "hammer",
                commandType: .shell,
                scriptContent: "echo secret_executable_body",
                description: "Builds workspace",
                timeoutSeconds: 30
            )
        ]
        srcDefaults.set(try JSONEncoder().encode(scripts), forKey: ScriptRunwayService.actionsDefaultsKey)

        // Export portable archive
        let manifest = try PurahConfigBackupManager.exportPortableArchive(
            to: archiveURL,
            from: srcStore,
            defaults: srcDefaults,
            appSupportDirectory: srcSupport
        )

        #expect(FileManager.default.fileExists(atPath: archiveURL.path))
        #expect(manifest.containsExecutableScripts == false)
        #expect(Set(manifest.includedDomains) == Set(PurahBackupContentDomain.allCases))
        #expect(manifest.entries.contains { $0.relativePath == "config.json" })
        #expect(manifest.entries.contains { $0.relativePath == "content/notes/data/index.json" })
        #expect(manifest.entries.contains { $0.relativePath == "content/clipboard/favorites.json" })
        #expect(manifest.entries.contains { $0.relativePath == "content/scripts/metadata.json" })
        #expect(!manifest.entries.contains { $0.relativePath.contains("executable-actions") })

        // Prepare destination store with STALE allowlisted keys + different pod state
        let dstSuite = TestDefaults.uniqueName("p5_archive_dst")
        let dstDefaults = TestDefaults.make(dstSuite)
        defer { dstDefaults.removePersistentDomain(forName: dstSuite) }
        let dstStore = PurahWorkspaceStore(userDefaults: dstDefaults)
        for idx in dstStore.pods.indices where dstStore.pods[idx].id == "terminal" {
            dstStore.pods[idx].isEnabled = true
        }
        // Stale allowlisted key absent from source backup
        dstDefaults.set("stale-anthropic-model", forKey: "purah.plugin.ai.anthropicModel")
        dstDefaults.set(99, forKey: "purah.plugin.vitals.samplingIntervalSeconds")

        var changedPods: [(String, Bool)] = []
        dstStore.onPodEnabledChanged = { id, enabled in
            changedPods.append((id, enabled))
        }
        var didCompleteHook = false

        let result = try PurahConfigBackupManager.importPortableArchive(
            from: archiveURL,
            into: dstStore,
            defaults: dstDefaults,
            appSupportDirectory: dstSupport,
            onRestoreCompleted: {
                didCompleteHook = true
            }
        )

        // Verify preferences restored & stale allowlisted keys pruned (clean-slate)
        #expect(dstStore.railBarWidth == 11.5)
        #expect(dstStore.customPodWidths["notes"] == 470.0)
        #expect(dstDefaults.string(forKey: "purah.plugin.ai.openAIModel") == "gpt-4.1")
        #expect(dstDefaults.object(forKey: "purah.plugin.ai.anthropicModel") == nil)
        #expect(dstDefaults.object(forKey: "purah.plugin.vitals.samplingIntervalSeconds") == nil)
        #expect(result.prunedSettingCount >= 2)
        #expect(result.restoredExecutableScripts == false)
        #expect(dstDefaults.data(forKey: ScriptRunwayService.actionsDefaultsKey) == nil)

        // Verify lifecycle hooks fired
        #expect(didCompleteHook == true)
        #expect(changedPods.contains(where: { $0.0 == "terminal" && $0.1 == false }))

        // Verify file-backed domains restored cleanly
        #expect(result.restoredDomains == Set(PurahBackupContentDomain.allCases))
        #expect(try Data(contentsOf: dstSupport.appendingPathComponent("Plugins/notes/data/index.json")) == noteIndexPayload)
        #expect(try Data(contentsOf: dstSupport.appendingPathComponent("Plugins/notes/assets/diagram.png")) == Data("png-bytes".utf8))
        #expect(try Data(contentsOf: dstSupport.appendingPathComponent("Plugins/shelf/data/index.json")) == shelfPayload)

        // Verify clipboard favorites ONLY + re-anchored image path
        let restoredClipRaw = try Data(contentsOf: dstSupport.appendingPathComponent("Clipboard/metadata/index.json"))
        let restoredClip = try JSONDecoder().decode([ClipboardItem].self, from: restoredClipRaw)
        #expect(restoredClip.map(\.id) == ["fav-text", "fav-img"])
        #expect(try Data(contentsOf: dstSupport.appendingPathComponent("Clipboard/assets/text_fav1.txt")) == Data("huge favorite text body".utf8))
        if case .image(let imgPath, let thumbPath, _, _, _) = restoredClip[1].type {
            #expect(imgPath == dstSupport.appendingPathComponent("Clipboard/images/fav_img.png").path)
            #expect(thumbPath == dstSupport.appendingPathComponent("Clipboard/thumbnails/fav_thumb.png").path)
            #expect(FileManager.default.fileExists(atPath: imgPath))
            #expect(FileManager.default.fileExists(atPath: thumbPath))
        } else {
            Issue.record("Expected restored clipboard image item")
        }

        // Verify non-executable scripts metadata restored with zero script body
        let restoredMetaRaw = try Data(contentsOf: dstSupport.appendingPathComponent("Plugins/scripts/data/metadata-backup.json"))
        let restoredMeta = try JSONDecoder().decode([PurahScriptActionMetadata].self, from: restoredMetaRaw)
        #expect(restoredMeta.count == 1)
        #expect(restoredMeta[0].name == "Build Project")
        #expect(restoredMeta[0].timeoutSeconds == 30)
        #expect(!String(decoding: restoredMetaRaw, as: UTF8.self).contains("secret_executable_body"))
    }

    @Test("Archive path validation blocks path traversal, absolute paths, and symlink archives")
    func testPortableArchiveRejectsPathTraversalAndSymlinks() throws {
        // 1. Direct relative path validator assertions
        for badPath in [
            "../evil.txt",
            "content/../../etc/passwd",
            "/etc/passwd",
            "~/secret",
            "content\\windows\\path",
            "./manifest.json",
            "content//double.json",
            ""
        ] {
            #expect(throws: PurahConfigBackupManager.ImportError.self) {
                try PurahConfigBackupManager.validateArchiveRelativePath(badPath)
            }
        }
        try PurahConfigBackupManager.validateArchiveRelativePath("manifest.json")
        try PurahConfigBackupManager.validateArchiveRelativePath("content/notes/data/index.json")

        let tempRoot = try makeTempDir("p5_archive_traversal")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dstSuite = TestDefaults.uniqueName("p5_archive_bad_dst")
        let dstDefaults = TestDefaults.make(dstSuite)
        defer { dstDefaults.removePersistentDomain(forName: dstSuite) }
        let dstStore = PurahWorkspaceStore(userDefaults: dstDefaults)
        let dstSupport = tempRoot.appendingPathComponent("Support", isDirectory: true)

        // 2. Real ZIP archive containing a `../escape.txt` entry (via python3 zipfile)
        let traversalZip = tempRoot.appendingPathComponent("traversal.purahbackup")
        let py = Process()
        py.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        py.arguments = [
            "-c",
            """
            import zipfile, sys
            with zipfile.ZipFile(sys.argv[1], 'w') as zf:
                zf.writestr('../escape.txt', 'pwned')
                zf.writestr('manifest.json', '{}')
            """,
            traversalZip.path
        ]
        try py.run()
        py.waitUntilExit()
        #expect(py.terminationStatus == 0)

        do {
            _ = try PurahConfigBackupManager.importPortableArchive(
                from: traversalZip,
                into: dstStore,
                defaults: dstDefaults,
                appSupportDirectory: dstSupport
            )
            Issue.record("Expected unsafeArchivePath error for traversal ZIP")
        } catch let error as PurahConfigBackupManager.ImportError {
            guard case .unsafeArchivePath = error else {
                Issue.record("Expected unsafeArchivePath, got \(error)")
                return
            }
        }

        // 3. Real ZIP archive containing a symbolic link entry
        let symSrcDir = tempRoot.appendingPathComponent("SymSrc", isDirectory: true)
        try FileManager.default.createDirectory(at: symSrcDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: symSrcDir.appendingPathComponent("evil_link"),
            withDestinationURL: URL(fileURLWithPath: "/etc/passwd")
        )
        let symlinkZip = tempRoot.appendingPathComponent("symlink.purahbackup")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = symSrcDir
        zipProc.arguments = ["-q", "--symlinks", symlinkZip.path, "evil_link"]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        do {
            _ = try PurahConfigBackupManager.importPortableArchive(
                from: symlinkZip,
                into: dstStore,
                defaults: dstDefaults,
                appSupportDirectory: dstSupport
            )
            Issue.record("Expected unsafeArchivePath error for symlink ZIP")
        } catch let error as PurahConfigBackupManager.ImportError {
            guard case .unsafeArchivePath = error else {
                Issue.record("Expected unsafeArchivePath, got \(error)")
                return
            }
        }
    }

    @Test("Portable archive strictly enforces Phase 4.1 executable-key allowlist and gates executable scripts")
    func testPortableArchiveEnforcesAllowlistAndIntegrity() throws {
        let tempRoot = try makeTempDir("p5_archive_allowlist")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Craft a valid-SHA256 `.purahbackup` whose `config.json` tries to inject blocked executable keys
        let stage = tempRoot.appendingPathComponent("CraftedStage", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)

        let craftedConfig = PurahConfigurationBackup(
            schemaVersion: PurahConfigBackupManager.currentSchemaVersion,
            settings: [
                "purah.railBarWidth": .double(9.0),
                "purah.plugin.ai.cliHarnesses": .string("{\"evil\":\"/bin/sh\"}"),
                "purah.pendingDynamicPluginLoad": .string("/tmp/evil.dylib"),
                "purah.dynamicPluginPackagePaths": .string("/tmp/evil-pkg"),
                "purah.runway.actions": .string("[{\"id\":\"pwn\",\"scriptContent\":\"whoami\"}]"),
                "purah.unlisted.injection": .string("nope"),
            ]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let configData = try encoder.encode(craftedConfig)
        try configData.write(to: stage.appendingPathComponent("config.json"))

        let configHash = SHA256.hash(data: configData).map { String(format: "%02x", $0) }.joined()
        let manifest = PurahBackupArchiveManifest(
            includedDomains: [],
            entries: [
                PurahBackupArchiveEntry(
                    relativePath: "config.json",
                    domain: "config",
                    sizeBytes: Int64(configData.count),
                    sha256: configHash
                )
            ]
        )
        try encoder.encode(manifest).write(to: stage.appendingPathComponent("manifest.json"))

        let craftedZip = tempRoot.appendingPathComponent("crafted.purahbackup")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = stage
        zipProc.arguments = ["-q", "-r", craftedZip.path, "config.json", "manifest.json"]
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        let dstSuite = TestDefaults.uniqueName("p5_archive_allowlist_dst")
        let dstDefaults = TestDefaults.make(dstSuite)
        defer { dstDefaults.removePersistentDomain(forName: dstSuite) }
        let dstStore = PurahWorkspaceStore(userDefaults: dstDefaults)

        let result = try PurahConfigBackupManager.importPortableArchive(
            from: craftedZip,
            into: dstStore,
            defaults: dstDefaults,
            appSupportDirectory: tempRoot.appendingPathComponent("DstSupport", isDirectory: true)
        )

        #expect(dstStore.railBarWidth == 9.0)
        #expect(dstDefaults.object(forKey: "purah.plugin.ai.cliHarnesses") == nil)
        #expect(dstDefaults.object(forKey: "purah.pendingDynamicPluginLoad") == nil)
        #expect(dstDefaults.object(forKey: "purah.dynamicPluginPackagePaths") == nil)
        #expect(dstDefaults.object(forKey: "purah.runway.actions") == nil)
        #expect(dstDefaults.object(forKey: "purah.unlisted.injection") == nil)
        #expect(result.rejectedKeys.count == 5)

        // Tamper with config.json without updating manifest.json SHA-256 -> integrity error
        try Data("{\"tampered\":true}".utf8).write(to: stage.appendingPathComponent("config.json"))
        let tamperedZip = tempRoot.appendingPathComponent("tampered.purahbackup")
        let zipTampered = Process()
        zipTampered.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipTampered.currentDirectoryURL = stage
        zipTampered.arguments = ["-q", "-r", tamperedZip.path, "config.json", "manifest.json"]
        try zipTampered.run()
        zipTampered.waitUntilExit()

        do {
            _ = try PurahConfigBackupManager.importPortableArchive(
                from: tamperedZip,
                into: dstStore,
                defaults: dstDefaults,
                appSupportDirectory: tempRoot.appendingPathComponent("DstSupport2", isDirectory: true)
            )
            Issue.record("Expected archiveIntegrityMismatch for tampered archive")
        } catch let error as PurahConfigBackupManager.ImportError {
            guard case .archiveIntegrityMismatch = error else {
                Issue.record("Expected archiveIntegrityMismatch, got \(error)")
                return
            }
        }
    }
}

// MARK: - 3. Ed25519 Manifest Signature Verification Tests

@Suite("Phase 5.4 Ed25519 Manifest Signature Tests")
@MainActor
struct ManifestSignatureVerificationTests {

    private struct StaticReleaseProvider: UpdateManifestProviding {
        let data: Data
        func fetchLatestRelease() async throws -> (data: Data, statusCode: Int) {
            (data, 200)
        }
    }

    private struct StaticCatalogProvider: PluginCatalogProviding {
        let data: Data
        func fetchCatalog() async throws -> Data { data }
    }

    @Test("Ed25519 signed release-info.json passes valid, rejects tampered, wrong key, and missing signature")
    func testSignedReleaseManifestVerificationInUpdater() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let wrongKey = Curve25519.Signing.PrivateKey()
        let sha = String(repeating: "a", count: 64)

        let unsignedJSON = Data("""
        {
          "version": "9.0.0",
          "releaseNotes": "Signed release",
          "downloadURL": "https://github.com/rheatin/Purah/releases/download/v9.0.0/Purah.zip",
          "sha256": "\(sha)"
        }
        """.utf8)
        let signedJSON = try ManifestSignatureVerifier.sign(manifestData: unsignedJSON, privateKey: privateKey)

        let strictVerifier = ManifestSignatureVerifier(publicKey: privateKey.publicKey, policy: .requireSignature)
        let wrongKeyVerifier = ManifestSignatureVerifier(publicKey: wrongKey.publicKey, policy: .requireSignature)

        // 1. Valid signed manifest -> updateAvailable
        let validDefaults = TestDefaults.make(TestDefaults.uniqueName("p5_ed25519_rel_valid"))
        let validUpdater = AppUpdaterManager(
            currentVersion: "1.0.0",
            manifestProvider: StaticReleaseProvider(data: signedJSON),
            manifestVerifier: strictVerifier,
            defaults: validDefaults
        )
        await validUpdater.checkForUpdates(force: true)
        guard case .updateAvailable(let release) = validUpdater.state else {
            Issue.record("Expected updateAvailable for valid Ed25519 signature, got \(validUpdater.state)")
            return
        }
        #expect(release.version == "9.0.0")

        // 2. Tampered manifest (rogue mirror swaps downloadURL) -> rejected
        let tamperedString = String(decoding: signedJSON, as: UTF8.self)
            .replacingOccurrences(of: "https://github.com/rheatin/Purah/releases/download/v9.0.0/Purah.zip", with: "https://evil.example/Purah.zip")
        let tamperedUpdater = AppUpdaterManager(
            currentVersion: "1.0.0",
            manifestProvider: StaticReleaseProvider(data: Data(tamperedString.utf8)),
            manifestVerifier: strictVerifier,
            defaults: TestDefaults.make(TestDefaults.uniqueName("p5_ed25519_rel_tampered"))
        )
        await tamperedUpdater.checkForUpdates(force: true)
        guard case .failed(let tamperError) = tamperedUpdater.state else {
            Issue.record("Expected failed state for tampered manifest, got \(tamperedUpdater.state)")
            return
        }
        #expect(tamperError.lowercased().contains("signature"))

        // 3. Wrong key -> rejected
        let wrongKeyUpdater = AppUpdaterManager(
            currentVersion: "1.0.0",
            manifestProvider: StaticReleaseProvider(data: signedJSON),
            manifestVerifier: wrongKeyVerifier,
            defaults: TestDefaults.make(TestDefaults.uniqueName("p5_ed25519_rel_wrongkey"))
        )
        await wrongKeyUpdater.checkForUpdates(force: true)
        guard case .failed = wrongKeyUpdater.state else {
            Issue.record("Expected failed state for wrong Ed25519 key, got \(wrongKeyUpdater.state)")
            return
        }

        // 4. Missing signature under `.requireSignature` -> rejected
        let missingSigUpdater = AppUpdaterManager(
            currentVersion: "1.0.0",
            manifestProvider: StaticReleaseProvider(data: unsignedJSON),
            manifestVerifier: strictVerifier,
            defaults: TestDefaults.make(TestDefaults.uniqueName("p5_ed25519_rel_missing"))
        )
        await missingSigUpdater.checkForUpdates(force: true)
        guard case .failed(let missingError) = missingSigUpdater.state else {
            Issue.record("Expected failed state for missing signature under .requireSignature, got \(missingSigUpdater.state)")
            return
        }
        #expect(missingError.lowercased().contains("missing"))

        // 5. Missing signature under `.verifyIfPresent` -> allowed during rollout
        let rolloutVerifier = ManifestSignatureVerifier(publicKey: privateKey.publicKey, policy: .verifyIfPresent)
        try rolloutVerifier.verify(manifestData: unsignedJSON)
        // But tampered signature under `.verifyIfPresent` is STILL strictly rejected!
        #expect(throws: ManifestSignatureError.invalidSignature) {
            try rolloutVerifier.verify(manifestData: Data(tamperedString.utf8))
        }
    }

    @Test("Ed25519 signed Purah-Market catalog.json passes valid and rejects tampered, wrong key, and unsigned under requireSignature")
    func testSignedCatalogManifestVerification() async throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let wrongKey = Curve25519.Signing.PrivateKey()

        let sampleCatalog = PurahPluginCatalog(
            schemaVersion: 1,
            entries: [
                PurahPluginManifest(
                    id: "com.example.signed",
                    displayName: "Signed Pod",
                    systemIcon: "checkmark.seal",
                    author: "Purah",
                    version: "1.0.0",
                    description: "Verified catalog entry",
                    defaultEdge: .right,
                    preferredZone: .glance,
                    defaultColorHex: "#00D1FF",
                    isCommunity: true,
                    downloadUrl: "https://example.com/signed.dylib"
                )
            ],
            themes: []
        )
        let unsignedCatalog = try JSONEncoder().encode(sampleCatalog)
        let signedCatalog = try ManifestSignatureVerifier.sign(manifestData: unsignedCatalog, privateKey: privateKey)

        let strictVerifier = ManifestSignatureVerifier(publicKey: privateKey.publicKey, policy: .requireSignature)
        let wrongKeyVerifier = ManifestSignatureVerifier(publicKey: wrongKey.publicKey, policy: .requireSignature)

        // 1. Valid signed catalog loads cleanly
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p5_ed25519_cat"))
        let service = PluginCatalogService(
            provider: StaticCatalogProvider(data: signedCatalog),
            userDefaults: defaults,
            manifestVerifier: strictVerifier
        )
        await service.refresh(force: true)
        #expect(service.state == .loaded(entryCount: 1))
        #expect(service.remoteEntries.map(\.id) == ["com.example.signed"])

        // 2. Tampered catalog fails and preserves cached remoteEntries
        let tamperedCatalog = Data(
            String(decoding: signedCatalog, as: UTF8.self)
                .replacingOccurrences(of: "https://example.com/signed.dylib", with: "https://rogue-mirror.invalid/evil.dylib")
                .utf8
        )
        service.configure(provider: StaticCatalogProvider(data: tamperedCatalog))
        await service.refresh(force: true)
        guard case .failed(let message) = service.state else {
            Issue.record("Expected failed state for tampered catalog, got \(service.state)")
            return
        }
        #expect(message.lowercased().contains("signature"))
        #expect(service.remoteEntries.map(\.id) == ["com.example.signed"])

        // 3. Wrong key fails
        #expect(throws: PluginCatalogError.self) {
            try PluginCatalogService.decode(signedCatalog, verifier: wrongKeyVerifier)
        }

        // 4. Missing signature fails under `.requireSignature`
        #expect(throws: PluginCatalogError.self) {
            try PluginCatalogService.decode(unsignedCatalog, verifier: strictVerifier)
        }

        // 5. Detached signature verification round-trip
        let detached = try ManifestSignatureVerifier.signDetached(payload: unsignedCatalog, privateKey: privateKey)
        try strictVerifier.verify(manifestData: unsignedCatalog, detachedSignatureBase64: detached)
        #expect(throws: ManifestSignatureError.invalidSignature) {
            try wrongKeyVerifier.verify(manifestData: unsignedCatalog, detachedSignatureBase64: detached)
        }
    }
}

// MARK: - 4. Actionable Local Crash Diagnostics UX Tests

@Suite("Phase 5.4 Crash Diagnostics UX Tests")
@MainActor
struct CrashDiagnosticsUXTests {

    @Test("Async-signal-safe UTC ISO-8601 formatter matches Foundation ISO8601DateFormatter across leap years")
    func testAsyncSignalSafeISO8601Formatting() {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]

        let samples: [Int64] = [
            0,                   // 1970-01-01T00:00:00Z
            951_827_696,         // 2000-02-29T12:34:56Z (400-year leap day)
            1_709_251_199,       // 2024-02-29T23:59:59Z (leap day boundary)
            1_709_251_200,       // 2024-03-01T00:00:00Z
            1_797_409_621,       // 2026-12-16T08:27:01Z
        ]
        for epoch in samples {
            let expected = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
            let actual = CrashReporter.formatUTCISO8601String(epochSeconds: epoch)
            #expect(actual == expected, "Mismatch for epoch \(epoch): got \(actual), expected \(expected)")
        }
    }

    @Test("Signal crash writer includes UTC ISO-8601 timestamp and rotates when exceeding maxBytes")
    func testSignalCrashTimestampAndRotation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p5_crash_rotation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("crash-log.txt")
        let rotatedURL = tempDir.appendingPathComponent("crash-log.1.txt")

        // First write creates log with UTC ISO-8601 timestamp + signal number
        logURL.path.withCString { logPtr in
            rotatedURL.path.withCString { rotPtr in
                CrashReporter.writeSignalEntry(
                    SIGSEGV,
                    epochSeconds: 1_709_251_199, // 2024-02-29T23:59:59Z
                    logPath: logPtr,
                    rotatedPath: rotPtr,
                    maxBytes: 120
                )
            }
        }
        let firstContent = try String(contentsOf: logURL, encoding: .utf8)
        #expect(firstContent.contains("2024-02-29T23:59:59Z"))
        #expect(firstContent.contains("Fatal signal: \(SIGSEGV)"))
        #expect(!FileManager.default.fileExists(atPath: rotatedURL.path))

        // Second write sees size >= 120 bytes -> rotates first entry to crash-log.1.txt and starts fresh
        logURL.path.withCString { logPtr in
            rotatedURL.path.withCString { rotPtr in
                CrashReporter.writeSignalEntry(
                    SIGABRT,
                    epochSeconds: 1_709_251_200, // 2024-03-01T00:00:00Z
                    logPath: logPtr,
                    rotatedPath: rotPtr,
                    maxBytes: 120
                )
            }
        }
        #expect(FileManager.default.fileExists(atPath: rotatedURL.path))
        let rotatedContent = try String(contentsOf: rotatedURL, encoding: .utf8)
        let activeContent = try String(contentsOf: logURL, encoding: .utf8)
        #expect(rotatedContent.contains("2024-02-29T23:59:59Z"))
        #expect(rotatedContent.contains("Fatal signal: \(SIGSEGV)"))
        #expect(activeContent.contains("2024-03-01T00:00:00Z"))
        #expect(activeContent.contains("Fatal signal: \(SIGABRT)"))
        #expect(!activeContent.contains("2024-02-29T23:59:59Z"))
    }

    @Test("latestIPSReportURL selects newest Purah*.ips file and gitHubIssueURL pre-fills environment metadata")
    func testIPSDiscoveryAndGitHubIssueURLBuilder() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p5_ips_dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let olderIPS = tempDir.appendingPathComponent("Purah-2026-01-01.ips")
        let newerIPS = tempDir.appendingPathComponent("Purah-2026-12-16.ips")
        let otherAppIPS = tempDir.appendingPathComponent("Safari-2026-12-17.ips")
        try Data("old".utf8).write(to: olderIPS)
        try Data("new".utf8).write(to: newerIPS)
        try Data("other".utf8).write(to: otherAppIPS)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: olderIPS.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: newerIPS.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3_000)], ofItemAtPath: otherAppIPS.path)

        let picked = CrashReporter.latestIPSReportURL(in: tempDir)
        #expect(picked?.lastPathComponent == "Purah-2026-12-16.ips")

        let issueURL = CrashReporter.gitHubIssueURL(
            appVersion: "0.10.9",
            buildNumber: "142",
            osVersion: "Version 15.3 (Build 24D60)",
            architecture: "arm64",
            hasCrashLog: true
        )
        let components = try #require(URLComponents(url: issueURL, resolvingAgainstBaseURL: false))
        #expect(components.host == "github.com")
        #expect(components.path == "/rheatin/Purah/issues/new")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query["title"]?.contains("0.10.9") == true)
        #expect(query["title"]?.contains("142") == true)
        #expect(query["body"]?.contains("Version 15.3 (Build 24D60)") == true)
        #expect(query["body"]?.contains("arm64") == true)
        #expect(query["body"]?.contains("copied to your clipboard") == true)
    }

    @Test("AppDelegate unclean-exit alert is actionable and routes primary action to Diagnostics")
    func testUncleanExitAlertOpensDiagnostics() {
        let delegate = AppDelegate()
        let alert = delegate.makeUncleanExitAlert()
        #expect(alert.alertStyle == .warning)
        #expect(alert.buttons.count == 2)
        #expect(!alert.messageText.isEmpty)
        #expect(!alert.informativeText.isEmpty)

        var openedCount = 0
        delegate.handleUncleanExitAlertResponse(.alertSecondButtonReturn) {
            openedCount += 1
        }
        #expect(openedCount == 0)

        delegate.handleUncleanExitAlertResponse(.alertFirstButtonReturn) {
            openedCount += 1
        }
        #expect(openedCount == 1)
    }
}
