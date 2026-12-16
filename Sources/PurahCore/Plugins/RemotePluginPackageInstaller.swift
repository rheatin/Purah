// Sources/PurahCore/Plugins/RemotePluginPackageInstaller.swift
import Foundation
import CryptoKit

public enum RemotePluginInstallError: LocalizedError, Sendable, Equatable {
    case invalidPluginId(String)
    case missingDownloadURL(pluginId: String)
    case invalidDownloadURL(String)
    case downloadFailed(String)
    case downloadTooLarge(maxBytes: Int)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case unsupportedArtifact(String)
    case manifestMismatch(expectedId: String, actualId: String)
    case installationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPluginId(let id):
            return "Plugin id '\(id)' is invalid or reserved."
        case .missingDownloadURL(let pluginId):
            return "No download URL is published for plugin '\(pluginId)'."
        case .invalidDownloadURL(let raw):
            return "Invalid plugin download URL: \(raw)"
        case .downloadFailed(let detail):
            return "Plugin download failed: \(detail)"
        case .downloadTooLarge(let maxBytes):
            let mb = max(1, maxBytes / (1024 * 1024))
            return "Downloaded plugin exceeds the \(mb) MB safety limit."
        case .checksumMismatch(let expected, let actual):
            return "Downloaded plugin SHA-256 mismatch (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
        case .extractionFailed(let detail):
            return "Could not unpack plugin archive: \(detail)"
        case .unsupportedArtifact(let detail):
            return "Unsupported plugin package format: \(detail)"
        case .manifestMismatch(let expectedId, let actualId):
            return "Downloaded plugin manifest id '\(actualId)' does not match catalog id '\(expectedId)'."
        case .installationFailed(let detail):
            return "Could not install plugin files: \(detail)"
        }
    }
}

public protocol RemotePluginDataFetching: Sendable {
    func fetchData(from url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> Data
}

public struct URLSessionRemotePluginFetcher: RemotePluginDataFetching {
    public let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchData(from url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("Purah-Market/1", forHTTPHeaderField: "User-Agent")

        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw RemotePluginInstallError.downloadFailed("HTTP \(status)")
        }

        let expectedBytes = httpResponse.expectedContentLength
        if expectedBytes > Int64(maxBytes) {
            throw RemotePluginInstallError.downloadTooLarge(maxBytes: maxBytes)
        }

        var data = Data()
        if expectedBytes > 0 {
            data.reserveCapacity(Int(expectedBytes))
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count > maxBytes {
                throw RemotePluginInstallError.downloadTooLarge(maxBytes: maxBytes)
            }
        }
        return data
    }
}

public enum RemotePluginArtifactKind: Equatable, Sendable {
    /// A JavaScript plugin directory containing `manifest.json` and its entry script.
    case javaScriptBundle
    /// A compiled native dynamic library (`.dylib`).
    case dynamicLibrary(filename: String)
    /// A SwiftPM source package containing `Package.swift`.
    case swiftPackage
}

/// Result of downloading, checksum-verifying, and statically inspecting a remote
/// catalog plugin BEFORE user consent. No plugin code is compiled, loaded, or
/// executed to produce this value.
public struct StagedRemotePluginDownload: Identifiable, Sendable, Equatable {
    public var id: String { reviewManifest.id }
    public let catalogManifest: PurahPluginManifest
    public let reviewManifest: PurahPluginManifest
    public let stagingDirectory: URL
    public let artifactURL: URL
    public let kind: RemotePluginArtifactKind
    public let sha256: String

    public init(
        catalogManifest: PurahPluginManifest,
        reviewManifest: PurahPluginManifest,
        stagingDirectory: URL,
        artifactURL: URL,
        kind: RemotePluginArtifactKind,
        sha256: String
    ) {
        self.catalogManifest = catalogManifest
        self.reviewManifest = reviewManifest
        self.stagingDirectory = stagingDirectory
        self.artifactURL = artifactURL
        self.kind = kind
        self.sha256 = sha256
    }
}

/// Final on-disk location of an approved remote catalog plugin under
/// `~/Library/Application Support/Purah/InstalledPlugins/<id>/` (or an injected
/// base directory during tests).
public struct InstalledRemotePlugin: Sendable, Equatable {
    public let pluginId: String
    public let kind: RemotePluginArtifactKind
    public let installDirectory: URL
    public let artifactURL: URL
    public let manifest: PurahPluginManifest
    public let sha256: String

    public init(
        pluginId: String,
        kind: RemotePluginArtifactKind,
        installDirectory: URL,
        artifactURL: URL,
        manifest: PurahPluginManifest,
        sha256: String
    ) {
        self.pluginId = pluginId
        self.kind = kind
        self.installDirectory = installDirectory
        self.artifactURL = artifactURL
        self.manifest = manifest
        self.sha256 = sha256
    }
}

/// Downloads, SHA-256-verifies, statically stages, and commits remote Market
/// plugins into `InstalledPlugins/<id>/`.
public struct RemotePluginPackageInstaller: Sendable {
    public static let defaultMaxDownloadBytes = 50 * 1024 * 1024 // 50 MiB
    private static let maxExtractedBytes = 200 * 1024 * 1024 // 200 MiB
    private static let maxExtractedEntries = 5_000

    public static var defaultInstalledPluginsDirectory: URL {
        let baseRoot = PurahPluginFileStorage.isRunningTests
            ? PurahPluginFileStorage.testBaseDirectory.deletingLastPathComponent()
            : PurahPluginFileStorage.baseApplicationSupportDirectory.deletingLastPathComponent()
        return baseRoot.appendingPathComponent("InstalledPlugins", isDirectory: true)
    }

    public static var defaultStagingRootDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-remote-plugin-staging", isDirectory: true)
    }

    public let installedPluginsDirectory: URL
    public let stagingRootDirectory: URL
    public let fetcher: any RemotePluginDataFetching
    public let maxDownloadBytes: Int

    public init(
        installedPluginsDirectory: URL = RemotePluginPackageInstaller.defaultInstalledPluginsDirectory,
        stagingRootDirectory: URL = RemotePluginPackageInstaller.defaultStagingRootDirectory,
        fetcher: any RemotePluginDataFetching = URLSessionRemotePluginFetcher(),
        maxDownloadBytes: Int = RemotePluginPackageInstaller.defaultMaxDownloadBytes
    ) {
        self.installedPluginsDirectory = installedPluginsDirectory
        self.stagingRootDirectory = stagingRootDirectory
        self.fetcher = fetcher
        self.maxDownloadBytes = maxDownloadBytes
    }

    /// Downloads `manifest.downloadUrl` using `ReleaseMirror` failover, verifies
    /// `manifest.sha256` when present, and unpacks/stages the artifact for
    /// user security review without executing any plugin code.
    public func downloadAndStage(manifest: PurahPluginManifest) async throws -> StagedRemotePluginDownload {
        guard PurahPluginFileStorage.isValidPluginId(manifest.id),
              !PurahPluginFileStorage.isReservedBuiltInId(manifest.id) else {
            throw RemotePluginInstallError.invalidPluginId(manifest.id)
        }

        let rawURL = (manifest.downloadUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty else {
            throw RemotePluginInstallError.missingDownloadURL(pluginId: manifest.id)
        }
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            throw RemotePluginInstallError.invalidDownloadURL(rawURL)
        }

        let data = try await downloadWithMirrorFailover(from: url)
        let actualDigest = Self.sha256Hex(of: data)

        if let expectedDigest = manifest.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expectedDigest.isEmpty {
            guard actualDigest == expectedDigest else {
                throw RemotePluginInstallError.checksumMismatch(expected: expectedDigest, actual: actualDigest)
            }
        }

        let fm = FileManager.default
        let stagingDir = stagingRootDirectory
            .appendingPathComponent("\(manifest.id)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        do {
            let staged = try await stageDownloadedPayload(
                data: data,
                sourceURL: url,
                manifest: manifest,
                stagingDir: stagingDir,
                sha256: actualDigest
            )
            try validateRuntimeCompatibility(manifest: manifest, kind: staged.kind)
            return staged
        } catch {
            try? fm.removeItem(at: stagingDir)
            throw error
        }
    }

    /// Moves a user-approved staged download into `<installedPluginsDirectory>/<id>/`.
    public func commitStagedInstall(_ staged: StagedRemotePluginDownload) throws -> InstalledRemotePlugin {
        let pluginId = staged.reviewManifest.id
        guard PurahPluginFileStorage.isValidPluginId(pluginId),
              !PurahPluginFileStorage.isReservedBuiltInId(pluginId) else {
            throw RemotePluginInstallError.invalidPluginId(pluginId)
        }

        let fm = FileManager.default
        let targetDir = installedPluginsDirectory.appendingPathComponent(pluginId, isDirectory: true)
        let pendingDir = installedPluginsDirectory
            .appendingPathComponent(".\(pluginId).installing-\(UUID().uuidString)", isDirectory: true)

        do {
            try fm.createDirectory(at: installedPluginsDirectory, withIntermediateDirectories: true)

            let finalArtifactURL: URL
            switch staged.kind {
            case .javaScriptBundle, .swiftPackage:
                try fm.copyItem(at: staged.artifactURL, to: pendingDir)
                finalArtifactURL = targetDir

            case .dynamicLibrary(let filename):
                try fm.createDirectory(at: pendingDir, withIntermediateDirectories: true)
                let pendingDylib = pendingDir.appendingPathComponent(filename)
                try fm.copyItem(at: staged.artifactURL, to: pendingDylib)
                finalArtifactURL = targetDir.appendingPathComponent(filename)
            }

            if fm.fileExists(atPath: targetDir.path) {
                try fm.removeItem(at: targetDir)
            }
            try fm.moveItem(at: pendingDir, to: targetDir)
            try? fm.removeItem(at: staged.stagingDirectory)

            return InstalledRemotePlugin(
                pluginId: pluginId,
                kind: staged.kind,
                installDirectory: targetDir,
                artifactURL: finalArtifactURL,
                manifest: staged.reviewManifest,
                sha256: staged.sha256
            )
        } catch {
            try? fm.removeItem(at: pendingDir)
            throw RemotePluginInstallError.installationFailed(error.localizedDescription)
        }
    }

    /// Deletes a staged download when the user cancels consent or installation aborts.
    public func discardStagedDownload(_ staged: StagedRemotePluginDownload) {
        try? FileManager.default.removeItem(at: staged.stagingDirectory)
    }

    /// Stages a local `.purahplugin` (or `.zip`) archive on disk for static
    /// validation and installation without touching the network.
    public func stageLocalArchive(
        at archiveURL: URL,
        expectedPluginId: String? = nil
    ) async throws -> StagedRemotePluginDownload {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: archiveURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw RemotePluginInstallError.unsupportedArtifact("Archive not found at \(archiveURL.path).")
        }
        if let fileSize = try? archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           fileSize > maxDownloadBytes {
            throw RemotePluginInstallError.downloadTooLarge(maxBytes: maxDownloadBytes)
        }

        let data: Data
        do {
            data = try Data(contentsOf: archiveURL)
        } catch {
            throw RemotePluginInstallError.extractionFailed(error.localizedDescription)
        }
        guard data.count <= maxDownloadBytes else {
            throw RemotePluginInstallError.downloadTooLarge(maxBytes: maxDownloadBytes)
        }
        guard Self.looksLikeZipArchive(data) else {
            throw RemotePluginInstallError.unsupportedArtifact(
                "'\(archiveURL.lastPathComponent)' is not a valid .purahplugin ZIP archive."
            )
        }

        let digest = Self.sha256Hex(of: data)
        let stagingDir = stagingRootDirectory
            .appendingPathComponent("local-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        do {
            let stagedArchiveURL = stagingDir.appendingPathComponent("archive.zip")
            let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try data.write(to: stagedArchiveURL, options: .atomic)

            try await Self.extractZip(archiveURL: stagedArchiveURL, destinationDir: extractDir)
            try Self.verifyExtractedTreeSafety(rootDir: extractDir)

            let rootDir = Self.unwrapSingleTopLevelDirectory(in: extractDir)
            let manifestURL = rootDir.appendingPathComponent("manifest.json")
            guard fm.fileExists(atPath: manifestURL.path) else {
                throw RemotePluginInstallError.unsupportedArtifact(
                    "Archive is missing manifest.json."
                )
            }

            let manifestData = try Data(contentsOf: manifestURL)
            let decoded: PurahPluginManifest
            do {
                decoded = try JSONDecoder().decode(PurahPluginManifest.self, from: manifestData)
            } catch {
                throw RemotePluginInstallError.unsupportedArtifact(
                    "Invalid manifest.json: \(error.localizedDescription)"
                )
            }

            guard PurahPluginFileStorage.isValidPluginId(decoded.id),
                  !PurahPluginFileStorage.isReservedBuiltInId(decoded.id) else {
                throw RemotePluginInstallError.invalidPluginId(decoded.id)
            }
            if let expectedPluginId, decoded.id != expectedPluginId {
                throw RemotePluginInstallError.manifestMismatch(expectedId: expectedPluginId, actualId: decoded.id)
            }
            guard Self.hasValidJSEntry(in: rootDir, manifest: decoded) else {
                throw RemotePluginInstallError.unsupportedArtifact(
                    "Archive contains manifest.json but is missing a valid JavaScript entry script."
                )
            }

            return StagedRemotePluginDownload(
                catalogManifest: decoded,
                reviewManifest: decoded,
                stagingDirectory: stagingDir,
                artifactURL: rootDir,
                kind: .javaScriptBundle,
                sha256: digest
            )
        } catch {
            try? fm.removeItem(at: stagingDir)
            throw error
        }
    }

    /// Lowercase hex SHA-256 of in-memory data.
    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private

    private func downloadWithMirrorFailover(from url: URL) async throws -> Data {
        let candidates = ReleaseMirror.candidates(for: url)
        var lastError: Error = RemotePluginInstallError.downloadFailed("No mirror candidates available.")

        for (index, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            let timeout: TimeInterval = index == 0 ? 10.0 : 20.0
            do {
                let data = try await fetcher.fetchData(from: candidate, timeout: timeout, maxBytes: maxDownloadBytes)
                guard !data.isEmpty else {
                    lastError = RemotePluginInstallError.downloadFailed("Server returned an empty payload.")
                    continue
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as RemotePluginInstallError {
                if case .downloadTooLarge = error {
                    throw error
                }
                lastError = error
            } catch {
                lastError = RemotePluginInstallError.downloadFailed(error.localizedDescription)
            }
        }

        if let installError = lastError as? RemotePluginInstallError {
            throw installError
        }
        throw RemotePluginInstallError.downloadFailed(lastError.localizedDescription)
    }

    private func stageDownloadedPayload(
        data: Data,
        sourceURL: URL,
        manifest: PurahPluginManifest,
        stagingDir: URL,
        sha256: String
    ) async throws -> StagedRemotePluginDownload {
        let ext = sourceURL.pathExtension.lowercased()
        let isZip = ext == "zip" || ext == "purahplugin" || Self.looksLikeZipArchive(data)
        let isDylib = !isZip && (ext == "dylib" || Self.looksLikeMachO(data))
        let isJS = !isZip && !isDylib && (ext == "js" || manifest.runtime?.lowercased() == "js")

        if isZip {
            return try await stageZipArchive(
                data: data,
                manifest: manifest,
                stagingDir: stagingDir,
                sha256: sha256
            )
        }

        if isDylib {
            let filename = Self.safeDylibFilename(from: sourceURL, pluginId: manifest.id)
            let dylibDir = stagingDir.appendingPathComponent("dylib", isDirectory: true)
            try FileManager.default.createDirectory(at: dylibDir, withIntermediateDirectories: true)
            let dylibURL = dylibDir.appendingPathComponent(filename)
            try data.write(to: dylibURL, options: .atomic)
            return StagedRemotePluginDownload(
                catalogManifest: manifest,
                reviewManifest: manifest,
                stagingDirectory: stagingDir,
                artifactURL: dylibURL,
                kind: .dynamicLibrary(filename: filename),
                sha256: sha256
            )
        }

        if isJS {
            let bundleDir = stagingDir.appendingPathComponent("js-bundle", isDirectory: true)
            try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
            let entryFilename = Self.safeJSEntryFilename(from: manifest, sourceURL: sourceURL)
            let scriptURL = bundleDir.appendingPathComponent(entryFilename)
            try data.write(to: scriptURL, options: .atomic)

            var bundledManifest = manifest
            bundledManifest.entry = entryFilename
            let manifestData = try JSONEncoder().encode(bundledManifest)
            try manifestData.write(to: bundleDir.appendingPathComponent("manifest.json"), options: .atomic)

            return StagedRemotePluginDownload(
                catalogManifest: manifest,
                reviewManifest: bundledManifest,
                stagingDirectory: stagingDir,
                artifactURL: bundleDir,
                kind: .javaScriptBundle,
                sha256: sha256
            )
        }

        throw RemotePluginInstallError.unsupportedArtifact(
            "Expected a .js file, .purahplugin / .zip JS plugin bundle, .dylib binary, or zipped Swift Package."
        )
    }

    private func stageZipArchive(
        data: Data,
        manifest: PurahPluginManifest,
        stagingDir: URL,
        sha256: String
    ) async throws -> StagedRemotePluginDownload {
        let fm = FileManager.default
        let archiveURL = stagingDir.appendingPathComponent("archive.zip")
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try data.write(to: archiveURL, options: .atomic)

        try await Self.extractZip(archiveURL: archiveURL, destinationDir: extractDir)
        try Self.verifyExtractedTreeSafety(rootDir: extractDir)

        let rootDir = Self.unwrapSingleTopLevelDirectory(in: extractDir)

        // 1. Zipped Swift Package
        let packageSwiftURL = rootDir.appendingPathComponent("Package.swift")
        if fm.fileExists(atPath: packageSwiftURL.path) {
            let reviewManifest = try Self.resolvedManifestIfPresent(in: rootDir, fallback: manifest)
            return StagedRemotePluginDownload(
                catalogManifest: manifest,
                reviewManifest: reviewManifest,
                stagingDirectory: stagingDir,
                artifactURL: rootDir,
                kind: .swiftPackage,
                sha256: sha256
            )
        }

        // 2. Zipped JS Plugin Bundle (`manifest.json` + entry script)
        let manifestURL = rootDir.appendingPathComponent("manifest.json")
        if fm.fileExists(atPath: manifestURL.path) {
            let reviewManifest = try Self.decodeAndValidateManifest(at: manifestURL, expectedId: manifest.id)
            guard Self.hasValidJSEntry(in: rootDir, manifest: reviewManifest) else {
                throw RemotePluginInstallError.unsupportedArtifact(
                    "Archive contains manifest.json but is missing its JavaScript entry script."
                )
            }
            return StagedRemotePluginDownload(
                catalogManifest: manifest,
                reviewManifest: reviewManifest,
                stagingDirectory: stagingDir,
                artifactURL: rootDir,
                kind: .javaScriptBundle,
                sha256: sha256
            )
        }

        // 3. Zipped `.dylib`
        let contents = (try? fm.contentsOfDirectory(
            at: rootDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let topLevelDylibs = contents.filter { $0.pathExtension.lowercased() == "dylib" }
        if let dylib = topLevelDylibs.first {
            return StagedRemotePluginDownload(
                catalogManifest: manifest,
                reviewManifest: manifest,
                stagingDirectory: stagingDir,
                artifactURL: dylib,
                kind: .dynamicLibrary(filename: dylib.lastPathComponent),
                sha256: sha256
            )
        }

        // 4. Zipped standalone `.js` file (synthesize `manifest.json` from catalog manifest)
        let topLevelJS = contents.filter { $0.pathExtension.lowercased() == "js" }
        if topLevelJS.count == 1, let jsFile = topLevelJS.first {
            var bundledManifest = manifest
            bundledManifest.entry = jsFile.lastPathComponent
            let manifestData = try JSONEncoder().encode(bundledManifest)
            try manifestData.write(to: rootDir.appendingPathComponent("manifest.json"), options: .atomic)
            return StagedRemotePluginDownload(
                catalogManifest: manifest,
                reviewManifest: bundledManifest,
                stagingDirectory: stagingDir,
                artifactURL: rootDir,
                kind: .javaScriptBundle,
                sha256: sha256
            )
        }

        throw RemotePluginInstallError.unsupportedArtifact(
            "Archive did not contain a JS plugin bundle (manifest.json + script), Swift Package (Package.swift), or .dylib."
        )
    }

    private func validateRuntimeCompatibility(
        manifest: PurahPluginManifest,
        kind: RemotePluginArtifactKind
    ) throws {
        guard let runtime = manifest.runtime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !runtime.isEmpty else {
            return
        }
        switch (runtime, kind) {
        case ("js", .javaScriptBundle):
            return
        case ("swift", .dynamicLibrary), ("swift", .swiftPackage):
            return
        case ("js", _):
            throw RemotePluginInstallError.unsupportedArtifact(
                "Manifest declares runtime 'js', but the downloaded artifact is not a JavaScript plugin."
            )
        case ("swift", _):
            throw RemotePluginInstallError.unsupportedArtifact(
                "Manifest declares runtime 'swift', but the downloaded artifact is not a Swift plugin."
            )
        default:
            return
        }
    }

    private static func resolvedManifestIfPresent(
        in directory: URL,
        fallback: PurahPluginManifest
    ) throws -> PurahPluginManifest {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            return fallback
        }
        return try decodeAndValidateManifest(at: manifestURL, expectedId: fallback.id)
    }

    private static func decodeAndValidateManifest(
        at manifestURL: URL,
        expectedId: String
    ) throws -> PurahPluginManifest {
        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch {
            throw RemotePluginInstallError.unsupportedArtifact("Could not read manifest.json: \(error.localizedDescription)")
        }
        let decoded: PurahPluginManifest
        do {
            decoded = try JSONDecoder().decode(PurahPluginManifest.self, from: data)
        } catch {
            throw RemotePluginInstallError.unsupportedArtifact("Invalid manifest.json: \(error.localizedDescription)")
        }
        guard decoded.id == expectedId else {
            throw RemotePluginInstallError.manifestMismatch(expectedId: expectedId, actualId: decoded.id)
        }
        return decoded
    }

    private static func hasValidJSEntry(in directory: URL, manifest: PurahPluginManifest) -> Bool {
        let fm = FileManager.default
        let canonicalDir = directory.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPrefix = canonicalDir.path.hasSuffix("/") ? canonicalDir.path : canonicalDir.path + "/"

        let candidates: [String]
        if let declared = manifest.entry?.trimmingCharacters(in: .whitespacesAndNewlines), !declared.isEmpty {
            if declared.hasPrefix("/")
                || declared.hasPrefix("~")
                || declared.contains("\\")
                || declared.contains("\0")
                || declared.split(separator: "/").contains("..") {
                return false
            }
            candidates = [declared]
        } else {
            candidates = ["main.js", "index.js"]
        }

        for entry in candidates {
            let url = canonicalDir.appendingPathComponent(entry)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
                if resolved.path.hasPrefix(canonicalPrefix) {
                    return true
                }
            }
        }
        return false
    }

    private static func unwrapSingleTopLevelDirectory(in extractDir: URL) -> URL {
        let fm = FileManager.default
        let entries = ((try? fm.contentsOfDirectory(
            at: extractDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []).filter { $0.lastPathComponent != "__MACOSX" }

        if entries.count == 1,
           let only = entries.first,
           let values = try? only.resourceValues(forKeys: [.isDirectoryKey]),
           values.isDirectory == true {
            return only
        }
        return extractDir
    }

    private static func verifyExtractedTreeSafety(rootDir: URL) throws {
        let fm = FileManager.default
        let canonicalRoot = rootDir.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        guard let enumerator = fm.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .fileSizeKey]
        ) else {
            return
        }

        var count = 0
        var totalBytes = 0
        for case let itemURL as URL in enumerator {
            count += 1
            if count > maxExtractedEntries {
                throw RemotePluginInstallError.extractionFailed("Archive contains too many files.")
            }
            let values = try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
            if let fileSize = values?.fileSize {
                totalBytes += fileSize
                if totalBytes > maxExtractedBytes {
                    throw RemotePluginInstallError.extractionFailed("Extracted archive exceeds maximum allowed size.")
                }
            }
            let resolved = itemURL.standardizedFileURL.resolvingSymlinksInPath()
            if resolved.path != canonicalRoot.path && !resolved.path.hasPrefix(canonicalPrefix) {
                throw RemotePluginInstallError.extractionFailed("Archive contains a path escaping the plugin directory.")
            }
            if values?.isSymbolicLink == true {
                let dest = try? fm.destinationOfSymbolicLink(atPath: itemURL.path)
                if let dest {
                    let targetURL = dest.hasPrefix("/")
                        ? URL(fileURLWithPath: dest)
                        : itemURL.deletingLastPathComponent().appendingPathComponent(dest)
                    let resolvedTarget = targetURL.standardizedFileURL.resolvingSymlinksInPath()
                    if resolvedTarget.path != canonicalRoot.path && !resolvedTarget.path.hasPrefix(canonicalPrefix) {
                        throw RemotePluginInstallError.extractionFailed("Archive contains a symbolic link escaping the plugin directory.")
                    }
                }
            }
        }
    }

    private static func extractZip(archiveURL: URL, destinationDir: URL) async throws {
        guard let dittoPath = ProcessLaunchSanitizer.executablePath("/usr/bin/ditto"),
              FileManager.default.isExecutableFile(atPath: dittoPath) else {
            throw RemotePluginInstallError.extractionFailed("System archive extractor (/usr/bin/ditto) is unavailable.")
        }

        let arguments = ProcessLaunchSanitizer.argumentList(["-xk", archiveURL.path, destinationDir.path])
        let (status, stderrOutput) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Int32, String), Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: dittoPath)
            process.arguments = arguments
            let errPipe = Pipe()
            let errHandle = errPipe.fileHandleForReading
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errPipe

            process.terminationHandler = { proc in
                let data = errHandle.readDataToEndOfFile()
                try? errHandle.close()
                let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: (proc.terminationStatus, text))
            }

            do {
                try process.run()
            } catch {
                try? errHandle.close()
                continuation.resume(throwing: error)
            }
        }

        guard status == 0 else {
            throw RemotePluginInstallError.extractionFailed(
                stderrOutput.isEmpty ? "ditto exited with status \(status)" : stderrOutput
            )
        }
    }

    private static func looksLikeZipArchive(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data.prefix(4))
        return bytes[0] == 0x50 && bytes[1] == 0x4B && (bytes[2] == 0x03 || bytes[2] == 0x05)
    }

    private static func looksLikeMachO(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data.prefix(4))
        let magic = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        // 64-bit Mach-O (big/little endian) and Universal/Fat Mach-O
        return magic == 0xFEEDFACF || magic == 0xCFFAEDFE || magic == 0xCAFEBABE || magic == 0xBEBAFECA
    }

    private static func safeDylibFilename(from sourceURL: URL, pluginId: String) -> String {
        let candidate = sourceURL.lastPathComponent
        if candidate.lowercased().hasSuffix(".dylib"),
           !candidate.contains("/"),
           !candidate.contains(".."),
           !candidate.hasPrefix(".") {
            return candidate
        }
        return "lib\(pluginId).dylib"
    }

    private static func safeJSEntryFilename(from manifest: PurahPluginManifest, sourceURL: URL) -> String {
        if let declared = manifest.entry?.trimmingCharacters(in: .whitespacesAndNewlines),
           !declared.isEmpty,
           !declared.contains("/"),
           !declared.contains(".."),
           !declared.hasPrefix(".") {
            return declared
        }
        let fromURL = sourceURL.lastPathComponent
        if fromURL.lowercased().hasSuffix(".js"),
           !fromURL.contains("/"),
           !fromURL.contains(".."),
           !fromURL.hasPrefix(".") {
            return fromURL
        }
        return "main.js"
    }
}
