// Tests/PurahCoreTests/PluginEcosystemClosureTests.swift
import Testing
import Foundation
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("Plugin Ecosystem Closure Tests", .serialized)
@MainActor
struct PluginEcosystemClosureTests {

    // MARK: - 1. Scaffold Generator Tests

    @Test("PurahPluginScaffoldGenerator generates a complete compilable package structure")
    func testScaffoldPackageGeneration() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-scaffold-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let options = PurahPluginScaffoldOptions(
            pluginId: "com.example.ambientpod",
            displayName: "Ambient Pod",
            moduleName: "AmbientPod",
            author: "Tester",
            description: "An ambient status monitor pod.",
            systemIcon: "waveform.path.ecg",
            defaultEdge: .left,
            defaultColorHex: "#FF5733"
        )

        let packageURL = try PurahPluginScaffoldGenerator.generatePackage(options: options, in: tempDir)
        #expect(FileManager.default.fileExists(atPath: packageURL.path))

        // 1. Verify Package.swift
        let packageSwiftURL = packageURL.appendingPathComponent("Package.swift")
        #expect(FileManager.default.fileExists(atPath: packageSwiftURL.path))
        let packageSwiftContent = try String(contentsOf: packageSwiftURL, encoding: .utf8)
        #expect(packageSwiftContent.contains("name: \"AmbientPod\""))
        #expect(packageSwiftContent.contains("type: .dynamic"))

        // 2. Verify PurahExternalPluginSDK.swift
        let sdkURL = packageURL.appendingPathComponent("Sources/AmbientPod/PurahExternalPluginSDK.swift")
        #expect(FileManager.default.fileExists(atPath: sdkURL.path))
        let sdkContent = try String(contentsOf: sdkURL, encoding: .utf8)
        #expect(sdkContent.contains("struct PurahExternalContext"))
        #expect(sdkContent.contains("struct PurahExternalRailBarState"))
        #expect(sdkContent.contains("@_cdecl(\"purahSetHostActionBridge\")"))

        // 3. Verify AmbientPod.swift entry points (no duplicate purahSetHostActionBridge)
        let pluginSourceURL = packageURL.appendingPathComponent("Sources/AmbientPod/AmbientPod.swift")
        #expect(FileManager.default.fileExists(atPath: pluginSourceURL.path))
        let sourceContent = try String(contentsOf: pluginSourceURL, encoding: .utf8)
        #expect(sourceContent.contains("com.example.ambientpod"))
        #expect(sourceContent.contains("Ambient Pod"))
        #expect(sourceContent.contains("@_cdecl(\"purahPluginABIVersion\")"))
        #expect(sourceContent.contains("@_cdecl(\"purahPluginManifestJSON\")"))
        #expect(!sourceContent.contains("@_cdecl(\"purahSetHostActionBridge\")"))
        #expect(sourceContent.contains("@_cdecl(\"purahRailBarStateJSON\")"))
        #expect(sourceContent.contains("@_cdecl(\"purahHeaderAccessoryJSON\")"))
        #expect(sourceContent.contains("@_cdecl(\"purahSettingsSchemaJSON\")"))
        #expect(sourceContent.contains("@_cdecl(\"purahOnSettingChanged\")"))
        #expect(!sourceContent.contains("@_cdecl(\"purahCreateDrawerView\")"))
        #expect(sourceContent.contains("@_cdecl(\"purahCreateDrawerViewWithContext\")"))
        #expect(sourceContent.contains("@_cdecl(\"purahUpdateContext\")"))
        #expect(sourceContent.contains("PurahExternalPluginABI.abiVersion()"))

        // 3b. Verify zero duplicate @_cdecl symbol definitions across all generated Swift files
        // (ignoring doc/line comments that mention C-ABI symbol names).
        let combinedSources = [sdkContent, sourceContent]
        var seenCDeclSymbols: Set<String> = []
        for fileSource in combinedSources {
            let codeOnly = fileSource
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            for match in codeOnly.matches(of: /@_cdecl\("([^"]+)"\)/) {
                let symbol = String(match.output.1)
                #expect(
                    seenCDeclSymbols.insert(symbol).inserted,
                    "Duplicate @_cdecl symbol '\(symbol)' emitted in generated plugin package"
                )
            }
        }

        // 4. The embedded manifest must satisfy the real decoder. A scaffold
        // that omits a required key compiles fine and then fails at dlopen,
        // which is the worst place to discover it.
        let manifestStart = try #require(sourceContent.range(of: "private let manifestJSON = \"\"\""))
        let afterStart = sourceContent[manifestStart.upperBound...]
        let manifestEnd = try #require(afterStart.range(of: "\"\"\""))
        let manifestJSON = String(afterStart[..<manifestEnd.lowerBound])
        let manifest = try JSONDecoder().decode(
            PurahPluginManifest.self,
            from: Data(manifestJSON.utf8)
        )
        #expect(manifest.id == "com.example.ambientpod")
        #expect(manifest.preferredZone == .glance)
        #expect(manifest.defaultEdge == .left)
    }

    @Test("PurahPluginScaffoldGenerator module name sanitization rules")
    func testSanitizedModuleName() {
        #expect(PurahPluginScaffoldGenerator.sanitizedModuleName(from: "My Ambient Plugin") == "MyAmbientPlugin")
        #expect(PurahPluginScaffoldGenerator.sanitizedModuleName(from: "com.example.focus-timer") == "ComExampleFocusTimer")
        #expect(PurahPluginScaffoldGenerator.sanitizedModuleName(from: "123_counter") == "P123Counter")
        #expect(PurahPluginScaffoldGenerator.sanitizedModuleName(from: "") == "PurahPlugin")
    }

    @Test("PurahPluginScaffoldGenerator output compiles cleanly with swift build --disable-sandbox")
    func testScaffoldPackageCompilesCleanly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-scaffold-compile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let options = PurahPluginScaffoldOptions(
            pluginId: "com.example.compilecheck",
            displayName: "Compile Check",
            moduleName: "CompileCheck",
            author: "CI",
            description: "Verifies generated scaffold compiles cleanly under Swift 6.",
            systemIcon: "checkmark.seal",
            defaultEdge: .right,
            defaultColorHex: "#00D1FF"
        )

        let packageURL = try PurahPluginScaffoldGenerator.generatePackage(options: options, in: tempDir)
        let invocation = PluginJITCompiler.swiftInvocation(arguments: ["build", "--disable-sandbox"])

        let (status, output) = try await Self.runCommand(
            executableURL: invocation.executableURL,
            arguments: invocation.arguments,
            workingDirectory: packageURL
        )
        #expect(status == 0, "Generated scaffold failed to compile:\n\(output)")

        let binInvocation = PluginJITCompiler.swiftInvocation(arguments: ["build", "--disable-sandbox", "--show-bin-path"])
        let (binStatus, binOutput) = try await Self.runCommand(
            executableURL: binInvocation.executableURL,
            arguments: binInvocation.arguments,
            workingDirectory: packageURL
        )
        #expect(binStatus == 0)
        let binPath = binOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let dylibURL = URL(fileURLWithPath: binPath).appendingPathComponent("libCompileCheck.dylib")
        #expect(FileManager.default.fileExists(atPath: dylibURL.path), "Expected compiled dylib at \(dylibURL.path)")
    }

    @Test("PluginJITCompiler prefixes swift when falling back to /usr/bin/xcrun")
    func testSwiftInvocationXcrunFallback() {
        let direct = PluginJITCompiler.swiftInvocation(
            arguments: ["build", "-c", "release"],
            isExecutableFile: { $0 == "/usr/bin/swift" }
        )
        #expect(direct.executableURL.path == "/usr/bin/swift")
        #expect(direct.arguments == ["build", "-c", "release"])

        let fallback = PluginJITCompiler.swiftInvocation(
            arguments: ["build", "-c", "release"],
            isExecutableFile: { _ in false }
        )
        #expect(fallback.executableURL.path == "/usr/bin/xcrun")
        #expect(fallback.arguments == ["swift", "build", "-c", "release"])
    }

    private nonisolated static func runCommand(
        executableURL: URL,
        arguments: [String],
        workingDirectory: URL
    ) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.currentDirectoryURL = workingDirectory

            let pipe = Pipe()
            let handle = pipe.fileHandleForReading
            process.standardOutput = pipe
            process.standardError = pipe

            final class Box: @unchecked Sendable {
                let lock = NSLock()
                var data = Data()
                func append(_ chunk: Data) {
                    guard !chunk.isEmpty else { return }
                    lock.lock()
                    data.append(chunk)
                    lock.unlock()
                }
                func finish(_ tail: Data) -> String {
                    lock.lock()
                    defer { lock.unlock() }
                    if !tail.isEmpty { data.append(tail) }
                    return String(data: data, encoding: .utf8) ?? ""
                }
            }

            let box = Box()
            handle.readabilityHandler = { fh in
                box.append(fh.availableData)
            }
            process.terminationHandler = { proc in
                handle.readabilityHandler = nil
                let tail = handle.readDataToEndOfFile()
                try? handle.close()
                continuation.resume(returning: (proc.terminationStatus, box.finish(tail)))
            }
            do {
                try process.run()
            } catch {
                handle.readabilityHandler = nil
                try? handle.close()
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - 2. Package Path Persistence Tests

    @Test("PluginDynamicLoader remembers and forgets installed package path")
    func testPackagePathPersistence() {
        let loader = PluginDynamicLoader.shared
        let testId = "com.example.persisttest.\(UUID().uuidString)"
        let dylibPath = "/tmp/fake-\(UUID().uuidString).dylib"
        let packagePath = "/Users/test/Code/FakePackage"

        defer {
            loader.forgetInstalled(id: testId)
        }

        #expect(loader.installedPackagePath(for: testId) == nil)

        loader.rememberInstalled(path: dylibPath, packagePath: packagePath, for: testId)
        #expect(loader.installedPluginPaths[testId] == dylibPath)
        #expect(loader.installedPackagePath(for: testId) == packagePath)

        let persistedMap = UserDefaults.standard.dictionary(forKey: "purah.dynamicPluginPackagePaths") as? [String: String]
        #expect(persistedMap?[testId] == packagePath)

        loader.forgetInstalled(id: testId)
        #expect(loader.installedPluginPaths[testId] == nil)
        #expect(loader.installedPackagePath(for: testId) == nil)

        let clearedMap = UserDefaults.standard.dictionary(forKey: "purah.dynamicPluginPackagePaths") as? [String: String]
        #expect(clearedMap?[testId] == nil)
    }

    // MARK: - 3. Staged Security Review Flow Tests

    @Test("Staged review cancellation vs activation flow")
    func testStagedReviewLifecycle() {
        let uniqueId = "com.example.reviewtest.\(UUID().uuidString)"
        @MainActor
        final class ReviewTestPlugin: PurahPodPlugin {
            nonisolated let manifest: PurahPluginManifest

            init(id: String) {
                self.manifest = PurahPluginManifest(
                    id: id,
                    displayName: "Review Test Plugin",
                    systemIcon: "lock.shield",
                    description: "Test plugin for review flow",
                    defaultEdge: .left,
                    preferredZone: .goldenAction,
                    defaultColorHex: "#00E5FF"
                )
            }

            func makeDrawerView(context: PurahPluginContext) -> AnyView {
                AnyView(Text("Review Test Drawer"))
            }
        }

        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make("test_staged_review"))
        let plugin = ReviewTestPlugin(id: uniqueId)
        let fakeDylib = URL(fileURLWithPath: "/tmp/review-\(UUID().uuidString).dylib")
        let fakePackage = URL(fileURLWithPath: "/tmp/review-package-\(UUID().uuidString)")

        defer {
            PluginRegistry.shared.unregister(id: plugin.manifest.id, store: store)
            PluginRegistry.shared.unregisterCatalog(id: plugin.manifest.id)
            store.marketManager.uninstall(id: plugin.manifest.id)
            PluginDynamicLoader.shared.forgetInstalled(id: plugin.manifest.id)
            PluginDynamicLoader.shared.unloadPlugin(id: plugin.manifest.id)
        }

        // 1. Simulating cancellation: Plugin loaded in memory for inspection, but user cancels
        PluginDynamicLoader.shared.unloadPlugin(id: plugin.manifest.id)
        #expect(PluginRegistry.shared.plugin(for: plugin.manifest.id) == nil)
        #expect(store.marketManager.isInstalled(id: plugin.manifest.id) == false)
        #expect(PluginDynamicLoader.shared.installedPackagePath(for: plugin.manifest.id) == nil)
        #expect(PluginDynamicLoader.shared.installedPackagePath(for: plugin.manifest.id) == nil)

        // 2. Simulating approval: User clicks 'Trust & Install'
        PluginJITCompiler.shared.activateReviewedPlugin(
            plugin,
            dylibURL: fakeDylib,
            packageDir: fakePackage,
            store: store
        )

        #expect(PluginRegistry.shared.plugin(for: plugin.manifest.id) != nil)
        #expect(store.marketManager.isInstalled(id: plugin.manifest.id) == true)
        #expect(store.pods.contains { $0.id == plugin.manifest.id })
        #expect(PluginDynamicLoader.shared.installedPackagePath(for: plugin.manifest.id) == fakePackage.path)
    }
}

// MARK: - 4. Remote Market Plugin Install Tests

@Suite("PluginEcosystem Remote Market Plugin Install Tests", .serialized)
@MainActor
struct RemoteMarketPluginInstallTests {

    private final class MockRemoteFetcher: RemotePluginDataFetching, @unchecked Sendable {
        private let lock = NSLock()
        private let handler: @Sendable (URL) throws -> Data
        private var recordedURLs: [URL] = []

        init(handler: @escaping @Sendable (URL) throws -> Data) {
            self.handler = handler
        }

        var requestedURLs: [URL] {
            lock.withLock { recordedURLs }
        }

        func fetchData(from url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> Data {
            lock.withLock { recordedURLs.append(url) }
            let data = try handler(url)
            if data.count > maxBytes {
                throw RemotePluginInstallError.downloadTooLarge(maxBytes: maxBytes)
            }
            return data
        }
    }

    private func makeTempRoot(_ label: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-remote-market-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeManifest(
        id: String,
        downloadUrl: String?,
        sha256: String? = nil,
        runtime: String? = nil,
        entry: String? = nil
    ) -> PurahPluginManifest {
        PurahPluginManifest(
            id: id,
            displayName: "Remote Demo",
            systemIcon: "sparkles",
            author: "Community",
            version: "1.0.0",
            description: "Remote catalog plugin test fixture",
            defaultEdge: .right,
            preferredZone: .goldenAction,
            defaultColorHex: "#00D1FF",
            isCommunity: true,
            downloadUrl: downloadUrl,
            entry: entry,
            sha256: sha256,
            runtime: runtime
        )
    }

    private static let minimalJSPluginSource = """
    var plugin = {
        renderDrawer: function(ctx) {
            return { type: "text", text: "Hello from remote JS plugin" };
        },
        railBarState: function(ctx) {
            return { style: "solid", colorHex: "#00D1FF", hasContent: true };
        }
    };
    """

    private static func zipDirectory(_ sourceDir: URL, to archiveURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", sourceDir.path, archiveURL.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test("PurahPluginManifest decodes optional sha256 and runtime backward-compatibly")
    func testManifestSha256AndRuntimeBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "id": "com.example.legacy",
          "displayName": "Legacy Plugin",
          "systemIcon": "puzzlepiece",
          "author": "Author",
          "version": "1.0.0",
          "description": "No sha256 or runtime fields",
          "defaultEdge": "left",
          "preferredZone": "glance",
          "ergonomicWeight": 25.0,
          "minLengthRatio": 0.12,
          "defaultColorHex": "#00D1FF"
        }
        """
        let legacy = try JSONDecoder().decode(PurahPluginManifest.self, from: Data(legacyJSON.utf8))
        #expect(legacy.sha256 == nil)
        #expect(legacy.runtime == nil)

        let modernJSON = """
        {
          "id": "com.example.modern",
          "displayName": "Modern JS Plugin",
          "systemIcon": "sparkles",
          "author": "Author",
          "version": "1.2.0",
          "description": "Includes sha256 and runtime",
          "defaultEdge": "right",
          "preferredZone": "goldenAction",
          "ergonomicWeight": 30.0,
          "minLengthRatio": 0.14,
          "defaultColorHex": "#00D1FF",
          "isCommunity": true,
          "downloadUrl": "https://example.com/modern.js",
          "sha256": "abcdef0123456789",
          "runtime": "js"
        }
        """
        let modern = try JSONDecoder().decode(PurahPluginManifest.self, from: Data(modernJSON.utf8))
        #expect(modern.sha256 == "abcdef0123456789")
        #expect(modern.runtime == "js")

        let roundTripped = try JSONDecoder().decode(
            PurahPluginManifest.self,
            from: try JSONEncoder().encode(modern)
        )
        #expect(roundTripped.sha256 == "abcdef0123456789")
        #expect(roundTripped.runtime == "js")
    }

    @Test("Missing or blank downloadUrl fails cleanly with zero false install success")
    func testMissingDownloadURLFailsCleanly() async throws {
        let tempRoot = try makeTempRoot("missing-url")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let installedDir = tempRoot.appendingPathComponent("InstalledPlugins", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        let fetcher = MockRemoteFetcher { _ in Data("should-not-fetch".utf8) }
        let installer = RemotePluginPackageInstaller(
            installedPluginsDirectory: installedDir,
            stagingRootDirectory: stagingDir,
            fetcher: fetcher
        )

        let defaults = TestDefaults.make(TestDefaults.uniqueName("remote_missing_url"))
        let market = PluginMarketManager(availableCatalog: [], userDefaults: defaults)

        for badURL in [nil, "", "   "] as [String?] {
            let manifest = makeManifest(id: "com.example.nourl", downloadUrl: badURL)
            await #expect(throws: RemotePluginInstallError.missingDownloadURL(pluginId: "com.example.nourl")) {
                _ = try await installer.downloadAndStage(manifest: manifest)
            }
            #expect(market.install(id: manifest.id) == false)
            #expect(market.isInstalled(id: manifest.id) == false)
        }

        #expect(fetcher.requestedURLs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("com.example.nourl").path))
    }

    @Test("Non-HTTP(S) download URLs are rejected before fetching")
    func testInvalidDownloadURLSchemeRejected() async throws {
        let tempRoot = try makeTempRoot("bad-scheme")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fetcher = MockRemoteFetcher { _ in Data("nope".utf8) }
        let installer = RemotePluginPackageInstaller(
            installedPluginsDirectory: tempRoot.appendingPathComponent("InstalledPlugins", isDirectory: true),
            stagingRootDirectory: tempRoot.appendingPathComponent("Staging", isDirectory: true),
            fetcher: fetcher
        )

        let manifest = makeManifest(id: "com.example.fileurl", downloadUrl: "file:///etc/passwd")
        await #expect(throws: RemotePluginInstallError.invalidDownloadURL("file:///etc/passwd")) {
            _ = try await installer.downloadAndStage(manifest: manifest)
        }
        #expect(fetcher.requestedURLs.isEmpty)
    }

    @Test("Remote plugin download routes through ReleaseMirror failover")
    func testDownloadUsesReleaseMirrorFailover() async throws {
        let tempRoot = try makeTempRoot("mirror-failover")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let jsData = Data(Self.minimalJSPluginSource.utf8)
        let expectedSHA = RemotePluginPackageInstaller.sha256Hex(of: jsData)
        let originURL = "https://github.com/rheatin/Purah-Market/releases/download/v1.0.0/demo.js"
        let expectedCandidates = ReleaseMirror.candidates(for: URL(string: originURL)!)
        #expect(expectedCandidates.count > 1)

        let fetcher = MockRemoteFetcher { url in
            if url == expectedCandidates[0] {
                throw URLError(.timedOut)
            }
            return jsData
        }
        let installer = RemotePluginPackageInstaller(
            installedPluginsDirectory: tempRoot.appendingPathComponent("InstalledPlugins", isDirectory: true),
            stagingRootDirectory: tempRoot.appendingPathComponent("Staging", isDirectory: true),
            fetcher: fetcher
        )

        let manifest = makeManifest(
            id: "com.example.mirrored",
            downloadUrl: originURL,
            sha256: expectedSHA,
            runtime: "js"
        )
        let staged = try await installer.downloadAndStage(manifest: manifest)
        defer { installer.discardStagedDownload(staged) }

        #expect(fetcher.requestedURLs == Array(expectedCandidates.prefix(2)))
        #expect(staged.kind == .javaScriptBundle)
        #expect(staged.sha256 == expectedSHA)
    }

    @Test("SHA-256 verification succeeds on match and fails cleanly on mismatch")
    func testSha256MatchAndMismatch() async throws {
        let tempRoot = try makeTempRoot("sha256")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let installedDir = tempRoot.appendingPathComponent("InstalledPlugins", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        let jsData = Data(Self.minimalJSPluginSource.utf8)
        let actualSHA = RemotePluginPackageInstaller.sha256Hex(of: jsData)

        let fetcher = MockRemoteFetcher { _ in jsData }
        let installer = RemotePluginPackageInstaller(
            installedPluginsDirectory: installedDir,
            stagingRootDirectory: stagingDir,
            fetcher: fetcher
        )

        // 1. Mismatch must fail and leave neither staged nor installed files behind.
        let badManifest = makeManifest(
            id: "com.example.badsha",
            downloadUrl: "https://example.com/plugin.js",
            sha256: String(repeating: "0", count: 64),
            runtime: "js"
        )
        await #expect(
            throws: RemotePluginInstallError.checksumMismatch(
                expected: String(repeating: "0", count: 64),
                actual: actualSHA
            )
        ) {
            _ = try await installer.downloadAndStage(manifest: badManifest)
        }
        #expect(!FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("com.example.badsha").path))

        // 2. Matching digest (case-insensitive & trimmed) succeeds.
        let goodManifest = makeManifest(
            id: "com.example.goodsha",
            downloadUrl: "https://example.com/plugin.js",
            sha256: "  \(actualSHA.uppercased()) \n",
            runtime: "js"
        )
        let staged = try await installer.downloadAndStage(manifest: goodManifest)
        #expect(staged.sha256 == actualSHA)
        #expect(staged.kind == .javaScriptBundle)
        installer.discardStagedDownload(staged)
        #expect(!FileManager.default.fileExists(atPath: staged.stagingDirectory.path))
    }

    @Test("End-to-end remote JS plugin install stages before consent and activates cleanly into isolated InstalledPlugins")
    func testEndToEndRemoteJSPluginInstallAndConsentFlow() async throws {
        let tempRoot = try makeTempRoot("e2e-js")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let installedDir = tempRoot.appendingPathComponent("InstalledPlugins", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)
        let jsData = Data(Self.minimalJSPluginSource.utf8)
        let expectedSHA = RemotePluginPackageInstaller.sha256Hex(of: jsData)
        let pluginId = "com.example.remotejs.\(UUID().uuidString.prefix(8).lowercased())"

        let defaults = TestDefaults.make(TestDefaults.uniqueName("remote_e2e_store"))
        let jsDefaults = TestDefaults.make(TestDefaults.uniqueName("remote_e2e_js"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let jsLoader = JSPluginLoader(userDefaults: jsDefaults, pluginStorageDefaults: jsDefaults)
        let registry = PluginRegistry()
        registry.bindStore(store)

        let packageInstaller = RemotePluginPackageInstaller(
            installedPluginsDirectory: installedDir,
            stagingRootDirectory: stagingDir,
            fetcher: MockRemoteFetcher { _ in jsData }
        )
        let remoteInstaller = RemoteMarketPluginInstaller(
            packageInstaller: packageInstaller,
            jsLoader: jsLoader,
            registry: registry
        )

        let manifest = makeManifest(
            id: pluginId,
            downloadUrl: "https://example.com/plugins/\(pluginId).js",
            sha256: expectedSHA,
            runtime: "js"
        )
        store.marketManager.applyRemoteCatalog([manifest])
        #expect(store.marketManager.hasImplementation(for: pluginId) == false)

        // Stage for SecurityConfirmationSheet review — nothing installed yet.
        let staged = try await remoteInstaller.downloadAndStage(manifest: manifest)
        #expect(store.marketManager.isInstalled(id: pluginId) == false)
        #expect(!FileManager.default.fileExists(atPath: installedDir.appendingPathComponent(pluginId).path))

        // Cancelling consent discards staging and leaves state untouched.
        remoteInstaller.discardStagedDownload(staged)
        #expect(!FileManager.default.fileExists(atPath: staged.stagingDirectory.path))
        #expect(store.marketManager.isInstalled(id: pluginId) == false)

        // Approving consent commits into InstalledPlugins/<id>/ and mounts the pod.
        let stagedForApprove = try await remoteInstaller.downloadAndStage(manifest: manifest)
        let installed = try await remoteInstaller.commitAndActivate(
            stagedForApprove,
            store: store,
            marketManager: store.marketManager
        )

        let expectedInstallDir = installedDir.appendingPathComponent(pluginId, isDirectory: true)
        #expect(installed.installDirectory.standardizedFileURL == expectedInstallDir.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: expectedInstallDir.appendingPathComponent("manifest.json").path))
        #expect(FileManager.default.fileExists(atPath: expectedInstallDir.appendingPathComponent("\(pluginId).js").path))
        #expect(store.marketManager.isInstalled(id: pluginId) == true)
        #expect(store.pods.contains { $0.id == pluginId })
        #expect(jsLoader.installedFolderPath(for: pluginId) == expectedInstallDir.resolvingSymlinksInPath().path)
        #expect(registry.plugin(for: pluginId) != nil)
    }

    @Test("Zipped JS bundle, dylib, and zipped Swift package stage and commit cleanly, rejecting mismatches")
    func testZippedBundleDylibAndSwiftPackageInstall() async throws {
        let tempRoot = try makeTempRoot("formats")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let installedDir = tempRoot.appendingPathComponent("InstalledPlugins", isDirectory: true)
        let stagingDir = tempRoot.appendingPathComponent("Staging", isDirectory: true)

        // 1. Zipped JS plugin bundle
        let jsSourceDir = tempRoot.appendingPathComponent("ZippedJSPlugin", isDirectory: true)
        try FileManager.default.createDirectory(at: jsSourceDir, withIntermediateDirectories: true)
        let jsManifest = makeManifest(id: "com.example.zipjs", downloadUrl: "https://example.com/zipjs.zip", runtime: "js")
        try JSONEncoder().encode(jsManifest).write(to: jsSourceDir.appendingPathComponent("manifest.json"))
        try Data(Self.minimalJSPluginSource.utf8).write(to: jsSourceDir.appendingPathComponent("main.js"))
        let jsZipURL = tempRoot.appendingPathComponent("zipjs.zip")
        try Self.zipDirectory(jsSourceDir, to: jsZipURL)
        let jsZipData = try Data(contentsOf: jsZipURL)

        let jsInstaller = RemotePluginPackageInstaller(
            installedPluginsDirectory: installedDir,
            stagingRootDirectory: stagingDir,
            fetcher: MockRemoteFetcher { _ in jsZipData }
        )
        let stagedJSZip = try await jsInstaller.downloadAndStage(manifest: jsManifest)
        #expect(stagedJSZip.kind == .javaScriptBundle)
        let installedJSZip = try jsInstaller.commitStagedInstall(stagedJSZip)
        #expect(FileManager.default.fileExists(atPath: installedJSZip.installDirectory.appendingPathComponent("main.js").path))

        // 2. Zipped JS bundle whose manifest.json id does not match catalog id is rejected
        let wrongCatalogManifest = makeManifest(id: "com.example.other", downloadUrl: "https://example.com/zipjs.zip", runtime: "js")
        await #expect(
            throws: RemotePluginInstallError.manifestMismatch(
                expectedId: "com.example.other",
                actualId: "com.example.zipjs"
            )
        ) {
            _ = try await jsInstaller.downloadAndStage(manifest: wrongCatalogManifest)
        }

        // 3. Standalone .dylib staging & commit (plus runtime mismatch guard)
        let fakeDylibData = Data([0xCF, 0xFA, 0xED, 0xFE, 0x00, 0x01, 0x02, 0x03])
        let dylibInstaller = RemotePluginPackageInstaller(
            installedPluginsDirectory: installedDir,
            stagingRootDirectory: stagingDir,
            fetcher: MockRemoteFetcher { _ in fakeDylibData }
        )
        let dylibManifest = makeManifest(
            id: "com.example.nativedylib",
            downloadUrl: "https://example.com/libNativePod.dylib",
            sha256: RemotePluginPackageInstaller.sha256Hex(of: fakeDylibData),
            runtime: "swift"
        )
        let stagedDylib = try await dylibInstaller.downloadAndStage(manifest: dylibManifest)
        #expect(stagedDylib.kind == .dynamicLibrary(filename: "libNativePod.dylib"))
        let installedDylib = try dylibInstaller.commitStagedInstall(stagedDylib)
        #expect(FileManager.default.fileExists(atPath: installedDylib.artifactURL.path))
        #expect(installedDylib.artifactURL.lastPathComponent == "libNativePod.dylib")

        let mismatchedRuntime = makeManifest(
            id: "com.example.wrongruntime",
            downloadUrl: "https://example.com/libNativePod.dylib",
            runtime: "js"
        )
        await #expect(throws: RemotePluginInstallError.self) {
            _ = try await dylibInstaller.downloadAndStage(manifest: mismatchedRuntime)
        }

        // 4. Zipped Swift Package staging & commit
        let swiftPkgParent = tempRoot.appendingPathComponent("SwiftPkgSrc", isDirectory: true)
        try FileManager.default.createDirectory(at: swiftPkgParent, withIntermediateDirectories: true)
        let generatedPkg = try PurahPluginScaffoldGenerator.generatePackage(
            options: PurahPluginScaffoldOptions(pluginId: "com.example.zipswift", displayName: "Zip Swift"),
            in: swiftPkgParent
        )
        let swiftZipURL = tempRoot.appendingPathComponent("zipswift.zip")
        try Self.zipDirectory(generatedPkg, to: swiftZipURL)
        let swiftZipData = try Data(contentsOf: swiftZipURL)

        let swiftInstaller = RemotePluginPackageInstaller(
            installedPluginsDirectory: installedDir,
            stagingRootDirectory: stagingDir,
            fetcher: MockRemoteFetcher { _ in swiftZipData }
        )
        let swiftManifest = makeManifest(
            id: "com.example.zipswift",
            downloadUrl: "https://example.com/zipswift.zip",
            sha256: RemotePluginPackageInstaller.sha256Hex(of: swiftZipData),
            runtime: "swift"
        )
        let stagedSwift = try await swiftInstaller.downloadAndStage(manifest: swiftManifest)
        #expect(stagedSwift.kind == .swiftPackage)
        let installedSwift = try swiftInstaller.commitStagedInstall(stagedSwift)
        #expect(FileManager.default.fileExists(atPath: installedSwift.artifactURL.appendingPathComponent("Package.swift").path))
    }
}
