// Sources/PurahUI/Theme/ThemeDynamicLoader.swift
import SwiftUI
import AppKit
import Foundation
import PurahCore

// MARK: - Theme C-ABI Vocabulary

/// Zero-dependency C-ABI contract for external Purah theme surface renderers.
public enum PurahThemeABI {
    public static let current = "1"

    public static let versionSymbol = "purahThemeABIVersion"
    public static let rendererIdSymbol = "purahThemeRendererId"
    public static let themePackJSONSymbol = "purahThemePackJSON"
    public static let underlayMaskSymbol = "purahThemeSupportedUnderlaySlotsMask"
    public static let overlayMaskSymbol = "purahThemeSupportedOverlaySlotsMask"
    public static let createUnderlaySymbol = "purahThemeCreateSurfaceUnderlayView"
    public static let createOverlaySymbol = "purahThemeCreateSurfaceOverlayView"
    public static let updateViewSymbol = "purahThemeUpdateSurfaceView"

    public static let bundleRendererFilename = "renderer.dylib"
    public static let allSlotsMask: UInt32 = 0b1_1111

    public static func slotBit(for slot: PurahThemeSurfaceSlot) -> UInt32 {
        switch slot {
        case .drawerContainer: return 1 << 0
        case .elevatedCard: return 1 << 1
        case .recessedWell: return 1 << 2
        case .tactileButton: return 1 << 3
        case .railBar: return 1 << 4
        }
    }

    public static func isCompatible(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines) == current
    }
}

// MARK: - Errors

public enum ThemeDynamicLoadError: LocalizedError, Sendable {
    case fileNotFound(String)
    case unsignedRenderer(String)
    case dlopenFailed(String)
    case missingEntrySymbol(String)
    case incompatibleABI(found: String, expected: String)
    case invalidRendererId(String)
    case compilationFailed(String)
    case missingThemePackManifest(String)
    case restartRequired(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "Theme renderer dynamic library not found at: \(path)"
        case .unsignedRenderer(let detail):
            return "Theme renderer signature validation failed: \(detail)"
        case .dlopenFailed(let msg):
            return "Failed to load theme renderer dynamic library: \(msg)"
        case .missingEntrySymbol(let sym):
            return "Theme renderer is missing required C-ABI symbol '\(sym)'."
        case .incompatibleABI(let found, let expected):
            return "Theme renderer targets ABI \(found), but this version of Purah requires ABI \(expected)."
        case .invalidRendererId(let id):
            return "Theme renderer identifier '\(id)' is invalid."
        case .compilationFailed(let log):
            return "Theme Swift Package compilation failed:\n\(log)"
        case .missingThemePackManifest(let detail):
            return "Theme package is missing a valid PurahThemePack manifest: \(detail)"
        case .restartRequired(let path):
            return "Purah already loaded \(path) in this process. Restart Purah to replace the resident theme renderer image."
        }
    }
}

// MARK: - Quantized Context Serialization

public extension PurahThemeSurfaceRenderContext {
    /// Quantizes geometry to 0.5pt increments so sub-pixel layout jitter cannot
    /// trigger redundant JSON encoding or C-ABI update calls.
    func quantizedForABI() -> PurahThemeSurfaceRenderContext {
        var copy = self
        copy.width = Self.quantizeHalfPoint(width)
        copy.height = Self.quantizeHalfPoint(height)
        return copy
    }

    func encodedSortedJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func quantizeHalfPoint(_ value: CGFloat) -> CGFloat {
        guard value.isFinite, value > 0 else { return 0 }
        return (value * 2.0).rounded() / 2.0
    }
}

// MARK: - Click-Through Host Container

/// Hard click-through container for dynamically loaded external theme surface views.
///
/// Guarantees:
/// 1. `hitTest(_:)` unconditionally returns `nil` so external theme chrome can
///    never block clicks, text input, hover corridors, or click-through.
/// 2. Pins the hosted view frame directly to `bounds` and reports
///    `noIntrinsicMetric` so hosted SwiftUI/AppKit views cannot trigger layout
///    feedback loops.
public final class PassThroughThemeHostContainerView: NSView {
    public let hostedView: NSView

    public init(hostedView: NSView) {
        self.hostedView = hostedView
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false

        hostedView.translatesAutoresizingMaskIntoConstraints = true
        hostedView.autoresizingMask = [.width, .height]
        hostedView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostedView.setContentHuggingPriority(.defaultLow, for: .vertical)
        hostedView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostedView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        hostedView.frame = bounds
        addSubview(hostedView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func layout() {
        super.layout()
        if hostedView.frame != bounds {
            hostedView.frame = bounds
        }
    }
}

// MARK: - NSViewRepresentable Bridge with Quantized Diff Gate

internal struct HostedThemeSurfaceNSView: NSViewRepresentable {
    typealias CreateViewFunc = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
    typealias UpdateViewFunc = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void

    let renderContext: PurahThemeSurfaceRenderContext
    let createFn: CreateViewFunc
    let updateFn: UpdateViewFunc?

    @MainActor
    final class Coordinator {
        var mountedPointer: UnsafeMutableRawPointer?
        var lastSentContext: PurahThemeSurfaceRenderContext?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    func makeNSView(context: Context) -> PassThroughThemeHostContainerView {
        let quantized = renderContext.quantizedForABI()
        context.coordinator.lastSentContext = quantized
        guard let json = quantized.encodedSortedJSONString() else {
            return PassThroughThemeHostContainerView(hostedView: NSView())
        }
        let rawPtr: UnsafeMutableRawPointer? = json.withCString { createFn($0) }
        guard let rawPtr else {
            return PassThroughThemeHostContainerView(hostedView: NSView())
        }
        context.coordinator.mountedPointer = rawPtr
        let hosted = Unmanaged<NSView>.fromOpaque(rawPtr).takeRetainedValue()
        return PassThroughThemeHostContainerView(hostedView: hosted)
    }

    @MainActor
    func updateNSView(_ nsView: PassThroughThemeHostContainerView, context: Context) {
        let quantized = renderContext.quantizedForABI()
        // Zero-redundant-update gate: skip JSON encoding & C-ABI call completely
        // unless quantized geometry or visual state actually changed.
        guard context.coordinator.lastSentContext != quantized else {
            return
        }
        context.coordinator.lastSentContext = quantized
        guard let updateFn, let pointer = context.coordinator.mountedPointer else {
            return
        }
        guard let json = quantized.encodedSortedJSONString() else {
            return
        }
        json.withCString { updateFn(pointer, $0) }
    }

    @MainActor
    static func dismantleNSView(_ nsView: PassThroughThemeHostContainerView, coordinator: Coordinator) {
        coordinator.mountedPointer = nil
        coordinator.lastSentContext = nil
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: PassThroughThemeHostContainerView,
        context: Context
    ) -> CGSize? {
        CGSize(
            width: max(0, proposal.width ?? renderContext.width),
            height: max(0, proposal.height ?? renderContext.height)
        )
    }
}

// MARK: - Dynamic C-ABI Surface Renderer

@MainActor
public final class DynamicABISurfaceRenderer: PurahThemeSurfaceRenderer {
    public typealias CreateViewFunc = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
    public typealias UpdateViewFunc = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void

    public nonisolated let id: String
    public nonisolated let underlaySlotsMask: UInt32
    public nonisolated let overlaySlotsMask: UInt32
    public nonisolated let combinedSlotsMask: UInt32
    public nonisolated let embeddedThemePackJSON: String?

    private let createUnderlayFn: CreateViewFunc?
    private let createOverlayFn: CreateViewFunc?
    private let updateViewFn: UpdateViewFunc?

    public init(
        id: String,
        underlaySlotsMask: UInt32,
        overlaySlotsMask: UInt32,
        embeddedThemePackJSON: String? = nil,
        createUnderlayFn: CreateViewFunc? = nil,
        createOverlayFn: CreateViewFunc? = nil,
        updateViewFn: UpdateViewFunc? = nil
    ) {
        let effectiveUnderlay = createUnderlayFn != nil ? (underlaySlotsMask & PurahThemeABI.allSlotsMask) : 0
        let effectiveOverlay = createOverlayFn != nil ? (overlaySlotsMask & PurahThemeABI.allSlotsMask) : 0
        self.id = id
        self.underlaySlotsMask = effectiveUnderlay
        self.overlaySlotsMask = effectiveOverlay
        self.combinedSlotsMask = effectiveUnderlay | effectiveOverlay
        self.embeddedThemePackJSON = embeddedThemePackJSON
        self.createUnderlayFn = createUnderlayFn
        self.createOverlayFn = createOverlayFn
        self.updateViewFn = updateViewFn
    }

    public func rendersCustomChrome(for slot: PurahThemeSurfaceSlot) -> Bool {
        (combinedSlotsMask & PurahThemeABI.slotBit(for: slot)) != 0
    }

    public func makeSurfaceUnderlay(context: PurahThemeSurfaceRenderContext) -> AnyView? {
        guard (underlaySlotsMask & PurahThemeABI.slotBit(for: context.slot)) != 0,
              let createUnderlayFn else {
            return nil
        }
        return AnyView(
            HostedThemeSurfaceNSView(
                renderContext: context,
                createFn: createUnderlayFn,
                updateFn: updateViewFn
            )
        )
    }

    public func makeSurfaceOverlay(context: PurahThemeSurfaceRenderContext) -> AnyView? {
        guard (overlaySlotsMask & PurahThemeABI.slotBit(for: context.slot)) != 0,
              let createOverlayFn else {
            return nil
        }
        return AnyView(
            HostedThemeSurfaceNSView(
                renderContext: context,
                createFn: createOverlayFn,
                updateFn: updateViewFn
            )
        )
    }
}

// MARK: - Dynamic Theme Loader

@MainActor
public final class ThemeDynamicLoader {
    public static let shared = ThemeDynamicLoader()

    private var loadedHandles: [String: UnsafeMutableRawPointer] = [:]
    private var loadedRenderersById: [String: DynamicABISurfaceRenderer] = [:]
    private var loadedPathsByRendererId: [String: String] = [:]
    private var rendererIdByBundlePath: [String: String] = [:]
    /// Images mapped via `dlopen` are deliberately kept resident for process lifetime.
    private var residentCanonicalPaths: Set<String> = []

    public init() {}

    public func isLoaded(id: String) -> Bool {
        loadedHandles[id] != nil
    }

    public func loadedPath(for id: String) -> String? {
        loadedPathsByRendererId[id]
    }

    public func rendererId(forBundleDylibPath path: String) -> String? {
        let canonical = canonicalPath(for: URL(fileURLWithPath: path))
        return rendererIdByBundlePath[canonical]
    }

    /// Associates a persisted `.purahtheme/renderer.dylib` path with an already-loaded
    /// renderer (used after JIT compilation so the current session reuses the in-memory
    /// Mach-O image without mapping a second copy).
    public func associateRenderer(id: String, withBundleDylibPath path: String) {
        let canonical = canonicalPath(for: URL(fileURLWithPath: path))
        rendererIdByBundlePath[canonical] = id
    }

    /// Loads a compiled theme renderer `.dylib` using `RTLD_NOW | RTLD_LOCAL` after
    /// verifying its code signature and C-ABI version.
    public func loadRenderer(from dylibURL: URL) throws -> DynamicABISurfaceRenderer {
        let path = dylibURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw ThemeDynamicLoadError.fileNotFound(path)
        }
        let canonical = canonicalPath(for: dylibURL)

        // Idempotent fast-path: if this canonical bundle path is already active in this
        // process (either directly or via JIT association), return the live renderer.
        if let existingId = rendererIdByBundlePath[canonical],
           let activeRenderer = loadedRenderersById[existingId] {
            return activeRenderer
        }

        if residentCanonicalPaths.contains(canonical) {
            throw ThemeDynamicLoadError.restartRequired(canonical)
        }

        try verifySignature(of: dylibURL)

        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            let errorMsg = dlerror().map { String(cString: $0) } ?? "Unknown dlopen error"
            throw ThemeDynamicLoadError.dlopenFailed(errorMsg)
        }
        residentCanonicalPaths.insert(canonical)

        try verifyABIVersion(handle: handle)

        guard let idSym = dlsym(handle, PurahThemeABI.rendererIdSymbol) else {
            throw ThemeDynamicLoadError.missingEntrySymbol(PurahThemeABI.rendererIdSymbol)
        }
        typealias CStringFunc = @convention(c) () -> UnsafePointer<CChar>?
        let idFn = unsafeBitCast(idSym, to: CStringFunc.self)
        guard let idPtr = idFn() else {
            throw ThemeDynamicLoadError.invalidRendererId("<null>")
        }
        let rendererId = String(cString: idPtr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rendererId.isEmpty else {
            throw ThemeDynamicLoadError.invalidRendererId(rendererId)
        }

        let packJSON: String? = dlsym(handle, PurahThemeABI.themePackJSONSymbol).flatMap { sym in
            let fn = unsafeBitCast(sym, to: CStringFunc.self)
            guard let ptr = fn() else { return nil }
            let raw = String(cString: ptr).trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw
        }

        typealias MaskFunc = @convention(c) () -> UInt32
        let createUnderlayFn = dlsym(handle, PurahThemeABI.createUnderlaySymbol)
            .map { unsafeBitCast($0, to: DynamicABISurfaceRenderer.CreateViewFunc.self) }
        let createOverlayFn = dlsym(handle, PurahThemeABI.createOverlaySymbol)
            .map { unsafeBitCast($0, to: DynamicABISurfaceRenderer.CreateViewFunc.self) }
        let updateViewFn = dlsym(handle, PurahThemeABI.updateViewSymbol)
            .map { unsafeBitCast($0, to: DynamicABISurfaceRenderer.UpdateViewFunc.self) }

        guard createUnderlayFn != nil || createOverlayFn != nil else {
            throw ThemeDynamicLoadError.missingEntrySymbol(
                "\(PurahThemeABI.createUnderlaySymbol) or \(PurahThemeABI.createOverlaySymbol)"
            )
        }

        let underlayMask: UInt32 = {
            guard createUnderlayFn != nil else { return 0 }
            if let sym = dlsym(handle, PurahThemeABI.underlayMaskSymbol) {
                let fn = unsafeBitCast(sym, to: MaskFunc.self)
                return fn() & PurahThemeABI.allSlotsMask
            }
            return PurahThemeABI.allSlotsMask
        }()

        let overlayMask: UInt32 = {
            guard createOverlayFn != nil else { return 0 }
            if let sym = dlsym(handle, PurahThemeABI.overlayMaskSymbol) {
                let fn = unsafeBitCast(sym, to: MaskFunc.self)
                return fn() & PurahThemeABI.allSlotsMask
            }
            return PurahThemeABI.allSlotsMask
        }()

        let renderer = DynamicABISurfaceRenderer(
            id: rendererId,
            underlaySlotsMask: underlayMask,
            overlaySlotsMask: overlayMask,
            embeddedThemePackJSON: packJSON,
            createUnderlayFn: createUnderlayFn,
            createOverlayFn: createOverlayFn,
            updateViewFn: updateViewFn
        )

        loadedHandles[rendererId] = handle
        loadedRenderersById[rendererId] = renderer
        loadedPathsByRendererId[rendererId] = canonical
        rendererIdByBundlePath[canonical] = rendererId
        return renderer
    }

    @discardableResult
    public func loadAndRegisterRenderer(
        from dylibURL: URL,
        registry: ThemeRendererRegistry = .shared
    ) throws -> DynamicABISurfaceRenderer {
        let renderer = try loadRenderer(from: dylibURL)
        registry.register(renderer)
        return renderer
    }

    /// Unregisters a dynamic renderer from `registry` without calling `dlclose`
    /// (preserving Swift runtime metadata safety).
    public func unloadRenderer(
        id: String,
        registry: ThemeRendererRegistry = .shared
    ) {
        if let handle = loadedHandles.removeValue(forKey: id) {
            _ = handle // Intentionally retained for process lifetime.
        }
        loadedRenderersById.removeValue(forKey: id)
        loadedPathsByRendererId.removeValue(forKey: id)
        rendererIdByBundlePath = rendererIdByBundlePath.filter { $0.value != id }
        registry.unregister(id: id)
    }

    private func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func verifySignature(of url: URL) throws {
        var staticCode: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard status == errSecSuccess, let code = staticCode else {
            throw ThemeDynamicLoadError.unsignedRenderer("cannot read code signature (OSStatus \(status))")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        let validity = SecStaticCodeCheckValidity(code, flags, nil)
        guard validity == errSecSuccess else {
            throw ThemeDynamicLoadError.unsignedRenderer("signature invalid (OSStatus \(validity))")
        }
    }

    private func verifyABIVersion(handle: UnsafeMutableRawPointer) throws {
        guard let sym = dlsym(handle, PurahThemeABI.versionSymbol) else {
            throw ThemeDynamicLoadError.missingEntrySymbol(PurahThemeABI.versionSymbol)
        }
        typealias VersionFunc = @convention(c) () -> UnsafePointer<CChar>?
        let versionFn = unsafeBitCast(sym, to: VersionFunc.self)
        guard let rawPtr = versionFn() else {
            throw ThemeDynamicLoadError.incompatibleABI(found: "<null>", expected: PurahThemeABI.current)
        }
        let declared = String(cString: rawPtr)
        guard PurahThemeABI.isCompatible(declared) else {
            throw ThemeDynamicLoadError.incompatibleABI(found: declared, expected: PurahThemeABI.current)
        }
    }
}

// MARK: - Sandboxed Off-Main-Actor Swift Theme Package Compiler

@MainActor
public final class ThemeJITCompiler {
    public static let shared = ThemeJITCompiler()

    public private(set) var lastCompilationError: String? = nil

    public init() {}

    nonisolated private static func swiftExecutableURL() -> URL {
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/swift") {
            return URL(fileURLWithPath: "/usr/bin/swift")
        }
        return URL(fileURLWithPath: "/usr/bin/xcrun")
    }

    nonisolated private static func runProcessOffMainThread(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL
    ) async throws -> (status: Int32, output: String) {
        guard let executablePath = ProcessLaunchSanitizer.executablePath(executableURL.path) else {
            throw ThemeDynamicLoadError.compilationFailed("Swift executable path is invalid.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ProcessLaunchSanitizer.argumentList(arguments)
        process.currentDirectoryURL = currentDirectoryURL
        let allowedEnvironmentKeys: Set<String> = [
            "PATH", "HOME", "TMPDIR", "USER", "SHELL", "SDKROOT", "LANG", "LC_ALL",
            "DEVELOPER_DIR",
        ]
        let environment = ProcessInfo.processInfo.environment.filter {
            allowedEnvironmentKeys.contains($0.key)
        }
        process.environment = ProcessLaunchSanitizer.environment(environment)

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        final class BufferBox: @unchecked Sendable {
            let lock = NSLock()
            var data = Data()

            func append(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                lock.lock()
                data.append(chunk)
                lock.unlock()
            }

            func finalize(remaining: Data) -> String {
                lock.lock()
                defer { lock.unlock() }
                if !remaining.isEmpty {
                    data.append(remaining)
                }
                return String(data: data, encoding: .utf8) ?? ""
            }
        }

        final class ContinuationGuard: @unchecked Sendable {
            let lock = NSLock()
            var isResumed = false

            func resumeOnce(_ action: () -> Void) {
                lock.lock()
                defer { lock.unlock() }
                if !isResumed {
                    isResumed = true
                    action()
                }
            }
        }

        let buffer = BufferBox()
        let resumeGuard = ContinuationGuard()
        let fileHandle = pipe.fileHandleForReading

        fileHandle.readabilityHandler = { handle in
            buffer.append(handle.availableData)
        }

        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { proc in
                fileHandle.readabilityHandler = nil
                let remaining = fileHandle.readDataToEndOfFile()
                try? fileHandle.close()
                let outputString = buffer.finalize(remaining: remaining)
                resumeGuard.resumeOnce {
                    continuation.resume(returning: (proc.terminationStatus, outputString))
                }
            }

            do {
                try process.run()
            } catch {
                fileHandle.readabilityHandler = nil
                try? fileHandle.close()
                resumeGuard.resumeOnce {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Compiles a local Swift Theme Package directory into a `.dylib` off the main actor.
    public func compilePackage(
        packageDir: URL,
        configuration: String = "release",
        disableSandbox: Bool = false
    ) async throws -> URL {
        let packageSwiftPath = packageDir.appendingPathComponent("Package.swift").path
        guard FileManager.default.fileExists(atPath: packageSwiftPath) else {
            throw ThemeDynamicLoadError.fileNotFound(packageSwiftPath)
        }

        var buildArgs = ["build", "-c", configuration]
        var binPathArgs = ["build", "-c", configuration, "--show-bin-path"]
        if disableSandbox {
            buildArgs.append("--disable-sandbox")
            binPathArgs.append("--disable-sandbox")
        }

        let buildResult = try await Self.runProcessOffMainThread(
            executableURL: Self.swiftExecutableURL(),
            arguments: buildArgs,
            currentDirectoryURL: packageDir
        )

        guard buildResult.status == 0 else {
            lastCompilationError = buildResult.output
            throw ThemeDynamicLoadError.compilationFailed(buildResult.output)
        }

        let binPathResult = try await Self.runProcessOffMainThread(
            executableURL: Self.swiftExecutableURL(),
            arguments: binPathArgs,
            currentDirectoryURL: packageDir
        )
        let binPath = binPathResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !binPath.isEmpty, FileManager.default.fileExists(atPath: binPath) else {
            throw ThemeDynamicLoadError.fileNotFound("Could not resolve binary output directory for package at \(packageDir.path)")
        }

        let binURL = URL(fileURLWithPath: binPath)
        let contents = (try? FileManager.default.contentsOfDirectory(at: binURL, includingPropertiesForKeys: nil)) ?? []
        guard let dylib = contents.first(where: { $0.pathExtension == "dylib" }) else {
            throw ThemeDynamicLoadError.fileNotFound(
                "No .dylib found in \(binPath). Ensure Package.swift declares .library(..., type: .dynamic, ...)."
            )
        }
        return dylib
    }

    /// Compiles a Swift Theme Package, resolves its `PurahThemePack` JSON (embedded via
    /// `purahThemePackJSON` or sibling `theme.json`), installs the `.purahtheme/` bundle
    /// containing `theme.json` + `renderer.dylib` into `packStore`, and registers the
    /// loaded renderer in `registry`.
    @discardableResult
    public func compileAndInstallThemePackage(
        packageDir: URL,
        into packStore: ThemePackStore,
        loader: ThemeDynamicLoader = .shared,
        registry: ThemeRendererRegistry = .shared,
        configuration: String = "release",
        disableSandbox: Bool = false
    ) async throws -> (pack: PurahThemePack, renderer: DynamicABISurfaceRenderer) {
        lastCompilationError = nil
        do {
            let builtDylibURL = try await compilePackage(
                packageDir: packageDir,
                configuration: configuration,
                disableSandbox: disableSandbox
            )
            let renderer = try loader.loadRenderer(from: builtDylibURL)

            let rawPackData: Data
            if let embedded = renderer.embeddedThemePackJSON, !embedded.isEmpty {
                rawPackData = Data(embedded.utf8)
            } else {
                let siblingManifest = packageDir.appendingPathComponent(ThemePackStore.bundleManifestFilename)
                guard FileManager.default.fileExists(atPath: siblingManifest.path) else {
                    throw ThemeDynamicLoadError.missingThemePackManifest(
                        "Neither purahThemePackJSON() nor a sibling theme.json was found in \(packageDir.lastPathComponent)."
                    )
                }
                rawPackData = try Data(contentsOf: siblingManifest)
            }

            var decodedPack = try JSONDecoder().decode(PurahThemePack.self, from: rawPackData)
            if decodedPack.surfaceSpec == nil {
                var synthesized = decodedPack.resolvedSurfaceSpec()
                synthesized.renderer = PurahThemeRendererBinding(rendererId: renderer.id)
                decodedPack.surfaceSpec = synthesized
            } else if decodedPack.surfaceSpec?.renderer == nil {
                decodedPack.surfaceSpec?.renderer = PurahThemeRendererBinding(rendererId: renderer.id)
            }

            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-theme-stage-\(UUID().uuidString).purahtheme", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stagingDir) }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let manifestData = try encoder.encode(decodedPack)
            try manifestData.write(
                to: stagingDir.appendingPathComponent(ThemePackStore.bundleManifestFilename),
                options: .atomic
            )

            let stagedDylib = stagingDir.appendingPathComponent(PurahThemeABI.bundleRendererFilename)
            try FileManager.default.copyItem(at: builtDylibURL, to: stagedDylib)

            for assetSubdir in ["textures", "fonts"] {
                let candidate = packageDir.appendingPathComponent(assetSubdir, isDirectory: true)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir),
                   isDir.boolValue {
                    try FileManager.default.copyItem(
                        at: candidate,
                        to: stagingDir.appendingPathComponent(assetSubdir, isDirectory: true)
                    )
                }
            }

            let installedPack = try packStore.importThemeBundle(from: stagingDir)
            if let persistedDylib = packStore.resolveBundleAssetURL(
                themeId: installedPack.id,
                relativePath: PurahThemeABI.bundleRendererFilename
            ) {
                loader.associateRenderer(id: renderer.id, withBundleDylibPath: persistedDylib.path)
            }
            registry.register(renderer)
            return (installedPack, renderer)
        } catch {
            lastCompilationError = error.localizedDescription
            throw error
        }
    }
}
