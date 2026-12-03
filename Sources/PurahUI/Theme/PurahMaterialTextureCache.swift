// Sources/PurahUI/Theme/PurahMaterialTextureCache.swift
import SwiftUI
import CoreGraphics
import ImageIO
import PurahCore

/// Deterministically synthesizes seamless, tileable 128x128 physical surface grain
/// bitmaps in memory keyed by `PurahNoiseGeneratorKind`, and decodes/caches custom
/// bundled texture images from `.purahtheme/` directories via ImageIO.
public final class PurahMaterialTextureCache: @unchecked Sendable {
    public static let shared = PurahMaterialTextureCache()
    public static let tileDimension: Int = 128

    private struct ProceduralCacheKey: Hashable {
        let generator: PurahNoiseGeneratorKind
        let isDark: Bool
    }

    private struct BundleAssetKey: Hashable {
        let bundleDirectoryPath: String
        let relativePath: String
    }

    private let lock = NSLock()
    private var proceduralCache: [ProceduralCacheKey: CGImage] = [:]
    private let bundledCache = NSCache<NSURL, CGImage>()
    private var bundledURLResolutionCache: [BundleAssetKey: URL?] = [:]
    private var failedBundledURLs: Set<URL> = []
    private var bundledURLsByBundleRoot: [String: Set<URL>] = [:]

    private init() {
        bundledCache.countLimit = 32
        bundledCache.totalCostLimit = 48 * 1024 * 1024
    }

    /// Synthesizes or retrieves a cached 128x128 procedural noise tile for `generator`.
    public func tileImage(for generator: PurahNoiseGeneratorKind, isDark: Bool) -> CGImage? {
        guard generator != .none else { return nil }
        let key = ProceduralCacheKey(generator: generator, isDark: isDark)

        lock.lock()
        if let existing = proceduralCache[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let image = Self.generateTile(generator: generator, isDark: isDark)

        lock.lock()
        if let image {
            proceduralCache[key] = image
        }
        lock.unlock()

        return image
    }

    /// Legacy convenience overload bridging `PurahThemeGrainKind` to `PurahNoiseGeneratorKind`.
    public func tileImage(for kind: PurahThemeGrainKind, isDark: Bool) -> CGImage? {
        tileImage(for: PurahNoiseGeneratorKind.fromLegacyGrainKind(kind), isDark: isDark)
    }

    /// Decodes a bundled texture image from disk once via `CGImageSourceCreateWithURL` and caches it in memory.
    public func bundledImage(at url: URL) -> CGImage? {
        let canonical = url.standardizedFileURL
        lock.lock()
        if let existing = bundledCache.object(forKey: canonical as NSURL) {
            lock.unlock()
            return existing
        }
        if failedBundledURLs.contains(canonical) {
            lock.unlock()
            return nil
        }
        lock.unlock()

        let decoded: CGImage?
        if let source = CGImageSourceCreateWithURL(canonical as CFURL, nil) {
            decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            decoded = nil
        }

        lock.lock()
        if let decoded {
            bundledCache.setObject(
                decoded,
                forKey: canonical as NSURL,
                cost: decoded.bytesPerRow * decoded.height
            )
        } else {
            failedBundledURLs.insert(canonical)
        }
        lock.unlock()

        return decoded
    }

    /// Resolves either a theme bundle's custom texture asset (`texture.assetRelativePath`)
    /// or its procedural noise tile (`texture.generator`).
    @MainActor
    public func textureImage(
        for spec: PurahSurfaceTextureSpec,
        themeId: String,
        isDark: Bool,
        store: ThemePackStore? = nil
    ) -> (image: CGImage, isBundledAsset: Bool)? {
        if let relativePath = spec.assetRelativePath, !relativePath.isEmpty {
            let resolvedStore = store ?? ThemeManager.shared.packStore
            if let bundleDirectory = resolvedStore.bundleDirectoryURL(for: themeId) {
                let key = BundleAssetKey(
                    bundleDirectoryPath: bundleDirectory.resolvingSymlinksInPath().path,
                    relativePath: relativePath
                )
                lock.lock()
                let cachedURL = bundledURLResolutionCache[key].flatMap { $0 }
                lock.unlock()

                let assetURL: URL?
                if let cachedURL {
                    assetURL = cachedURL
                } else {
                    assetURL = ThemePackStore.safeResolveAssetURL(
                        relativePath: relativePath,
                        inside: bundleDirectory
                    )
                    lock.lock()
                    bundledURLResolutionCache[key] = assetURL
                    lock.unlock()
                }

                if let assetURL, let image = bundledImage(at: assetURL) {
                    lock.lock()
                    bundledURLsByBundleRoot[key.bundleDirectoryPath, default: []].insert(assetURL.standardizedFileURL)
                    lock.unlock()
                    return (image, true)
                }
            }
        }
        if let procedural = tileImage(for: spec.generator, isDark: isDark) {
            return (procedural, false)
        }
        return nil
    }

    // MARK: - Deterministic Seamless Generator

    private static func generateTile(generator: PurahNoiseGeneratorKind, isDark: Bool) -> CGImage? {
        let size = tileDimension
        var pixels = [UInt8](repeating: 0, count: size * size * 4)

        switch generator {
        case .none:
            return nil
        case .anisotropicLinear:
            fillAnisotropicLinear(&pixels, size: size, isDark: isDark)
        case .organicFiber:
            fillOrganicFiber(&pixels, size: size, isDark: isDark)
        case .cellularEtch:
            fillCellularEtch(&pixels, size: size, isDark: isDark)
        case .uniformGaussian:
            fillUniformGaussian(&pixels, size: size, isDark: isDark)
        }

        let bytesPerRow = size * 4
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    @MainActor
    public func invalidateBundledAssets(for themeId: String) {
        guard let bundleDirectory = ThemeManager.shared.packStore.bundleDirectoryURL(for: themeId) else {
            return
        }
        invalidateBundledAssets(for: bundleDirectory)
    }

    public func invalidateBundledAssets(for bundleDirectory: URL) {
        let canonicalRoot = bundleDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = canonicalRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        lock.lock()
        let keysToRemove = bundledURLResolutionCache.keys.filter { key in
            let path = key.bundleDirectoryPath
            return path == rootPath || path.hasPrefix(rootPrefix)
        }
        var urlsToRemove = bundledURLsByBundleRoot.removeValue(forKey: rootPath) ?? []
        for key in keysToRemove {
            if let url = bundledURLResolutionCache[key] ?? nil {
                urlsToRemove.insert(url.standardizedFileURL)
            }
            bundledURLResolutionCache.removeValue(forKey: key)
        }
        let failedInRoot = failedBundledURLs.filter {
            $0.path == rootPath || $0.path.hasPrefix(rootPrefix)
        }
        urlsToRemove.formUnion(failedInRoot)
        failedBundledURLs.subtract(failedInRoot)
        lock.unlock()

        for url in urlsToRemove {
            bundledCache.removeObject(forKey: url.standardizedFileURL as NSURL)
        }
    }

    /// Horizontal anisotropic brushed hairline striations blended with fine micro-sparkle.
    private static func fillAnisotropicLinear(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
        let twoPiOverSize = (.pi * 2.0) / Double(size)
        for y in 0..<size {
            let rowA = hash01(x: 17, y: y, seed: 101) - 0.5
            let rowPrev = hash01(x: 17, y: (y - 1 + size) % size, seed: 101) - 0.5
            let rowNext = hash01(x: 17, y: (y + 1) % size, seed: 101) - 0.5
            let rowGroove = rowA * 0.68 + (rowPrev + rowNext) * 0.16
            let rowFine = hash01(x: 73, y: y, seed: 211) - 0.5
            let sineGroove = sin(Double(y) * twoPiOverSize * 21.0) * 0.30
                + cos(Double(y) * twoPiOverSize * 37.0) * 0.20
            let phase = hash01(x: 53, y: y, seed: 163) * .pi * 2.0

            for x in 0..<size {
                let xMod = 0.74 + 0.26 * sin(Double(x) * twoPiOverSize * 2.0 + phase)
                let xSlow = smoothPeriodicValue(x: x, y: y, size: size, freq: 4, seed: 157) - 0.5
                let brushed = (rowGroove * 0.58 + rowFine * 0.42 + sineGroove * 0.48) * xMod + xSlow * 0.22
                let beadSparkle = (hash01(x: x, y: y, seed: 11) - 0.5) * 0.96

                let signal = brushed * 0.78 + beadSparkle * 0.22
                let baseCenter = isDark ? 128.0 : 108.0
                let tone = UInt8(min(255, max(0, Int(baseCenter + signal * 225.0))))
                let alpha = UInt8(min(255, max(65, Int(118.0 + abs(signal) * 215.0))))
                writePremultiplied(&pixels, index: (y * size + x) * 4, r: tone, g: tone, b: tone, a: alpha)
            }
        }
    }

    /// Warm organic multi-scale woven fiber + subtle tooth.
    private static func fillOrganicFiber(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
        for y in 0..<size {
            for x in 0..<size {
                let fine = hash01(x: x, y: y, seed: 37) - 0.5
                let mid = smoothPeriodicValue(x: x, y: y, size: size, freq: 8, seed: 53) - 0.5
                let broad = smoothPeriodicValue(x: x, y: y, size: size, freq: 3, seed: 71) - 0.5

                // Interwoven fiber ridges along +/-45 deg wrap cleanly mod `size`
                let diagA = sin(Double((x + y) % size) * .pi * 2.0 / 32.0 + mid * 2.2)
                let diagB = cos(Double((x - y + size * 2) % size) * .pi * 2.0 / 24.0 + broad * 1.9)
                let fiber = (diagA * diagB) * 0.24

                let combined = fine * 0.48 + mid * 0.30 + broad * 0.22 + fiber
                let warmShift = combined >= 0
                let r: UInt8
                let g: UInt8
                let b: UInt8
                let alpha: UInt8
                if isDark {
                    r = warmShift ? 236 : 44
                    g = warmShift ? 222 : 39
                    b = warmShift ? 196 : 34
                    alpha = UInt8(min(255, max(45, Int(55.0 + abs(combined) * 255.0 * 1.85))))
                } else {
                    r = warmShift ? 255 : 104
                    g = warmShift ? 251 : 90
                    b = warmShift ? 240 : 68
                    alpha = UInt8(min(255, max(0, Int(abs(combined) * 255.0 * 1.72))))
                }
                writePremultiplied(&pixels, index: (y * size + x) * 4, r: r, g: g, b: b, a: alpha)
            }
        }
    }

    /// Cellular mineral strata + etched geometric concentric rings and cardinal ticks.
    private static func fillCellularEtch(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
        let half = Double(size) * 0.5
        for y in 0..<size {
            for x in 0..<size {
                let mineral = hash01(x: x, y: y, seed: 89) - 0.5
                let midStone = smoothPeriodicValue(x: x, y: y, size: size, freq: 10, seed: 97) - 0.5
                let broadStrata = smoothPeriodicValue(x: x, y: y, size: size, freq: 4, seed: 83) - 0.5

                let diagCoord = Double((x + y * 2) % size) / Double(size)
                let strataWave = sin(diagCoord * .pi * 2.0 * 5.0 + broadStrata * 3.6 + midStone * 1.4)
                let isVein = abs(strataWave + midStone * 0.35) < 0.095
                var signal = mineral * 0.50 + midStone * 0.32 + broadStrata * 0.24 + strataWave * 0.16
                if isVein {
                    signal += (isDark ? 0.32 : -0.34)
                }

                let dx = Double(x) - half
                let dy = Double(y) - half
                let radius = hypot(dx, dy)
                let angle = atan2(dy, dx)

                let onOuterRing = abs(radius - 44.0) <= 0.72 && abs(sin(angle * 2.0)) >= 0.14
                let onInnerRing = abs(radius - 28.0) <= 0.62 && abs(cos(angle * 2.0)) >= 0.16
                let onCardinalTick = ((abs(dx) <= 0.72 && radius >= 22.0 && radius <= 52.0)
                    || (abs(dy) <= 0.72 && radius >= 22.0 && radius <= 52.0))
                let onDiagonalTick = abs(abs(dx) - abs(dy)) <= 0.75 && radius >= 33.0 && radius <= 49.0
                let onCardinalNode = (hypot(dx - 44.0, dy) <= 1.75)
                    || (hypot(dx + 44.0, dy) <= 1.75)
                    || (hypot(dx, dy - 44.0) <= 1.75)
                    || (hypot(dx, dy + 44.0) <= 1.75)

                let r: UInt8
                let g: UInt8
                let b: UInt8
                let alpha: UInt8

                if onCardinalNode || onInnerRing {
                    if isDark {
                        r = 28; g = 225; b = 205
                        alpha = onCardinalNode ? 225 : 155
                    } else {
                        r = 0; g = 115; b = 104
                        alpha = onCardinalNode ? 210 : 140
                    }
                } else if onOuterRing || onCardinalTick || onDiagonalTick {
                    if isDark {
                        r = 217; g = 169; b = 78
                        alpha = 185
                    } else {
                        r = 140; g = 102; b = 36
                        alpha = 175
                    }
                } else {
                    let bright = signal >= 0
                    if isDark {
                        r = bright ? 172 : 20
                        g = bright ? 186 : 24
                        b = bright ? 202 : 34
                    } else {
                        r = bright ? 248 : 54
                        g = bright ? 244 : 50
                        b = bright ? 236 : 44
                    }
                    alpha = UInt8(min(255, max(45, Int(55.0 + abs(signal) * 255.0 * 1.70))))
                }
                writePremultiplied(&pixels, index: (y * size + x) * 4, r: r, g: g, b: b, a: alpha)
            }
        }
    }

    /// Fine uniform isotropic pebble grain.
    private static func fillUniformGaussian(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
        for y in 0..<size {
            for x in 0..<size {
                let fine = hash01(x: x, y: y, seed: 173) - 0.5
                let pebble = smoothPeriodicValue(x: x, y: y, size: size, freq: 24, seed: 191) - 0.5
                let signal = fine * 0.52 + pebble * 0.48
                let baseCenter = isDark ? 128.0 : 134.0
                let tone = UInt8(min(255, max(0, Int(baseCenter + signal * 118.0))))
                let alpha = UInt8(min(255, max(36, Int(62.0 + abs(signal) * 124.0))))
                writePremultiplied(&pixels, index: (y * size + x) * 4, r: tone, g: tone, b: tone, a: alpha)
            }
        }
    }

    private static func writePremultiplied(
        _ pixels: inout [UInt8],
        index: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        a: UInt8
    ) {
        let af = Double(a) / 255.0
        pixels[index] = UInt8(min(255, Int(Double(r) * af)))
        pixels[index + 1] = UInt8(min(255, Int(Double(g) * af)))
        pixels[index + 2] = UInt8(min(255, Int(Double(b) * af)))
        pixels[index + 3] = a
    }

    private static func hash01(x: Int, y: Int, seed: Int) -> Double {
        var n = UInt64(bitPattern: Int64(x &* 374761393 &+ y &* 668265263 &+ seed &* 1442695041))
        n ^= n >> 13
        n &*= 1274126177
        n ^= n >> 16
        return Double(n & 0xFFFF) / 65535.0
    }

    private static func smoothPeriodicValue(x: Int, y: Int, size: Int, freq: Int, seed: Int) -> Double {
        let fx = Double(x) * Double(freq) / Double(size)
        let fy = Double(y) * Double(freq) / Double(size)
        let x0 = Int(floor(fx)) % freq
        let y0 = Int(floor(fy)) % freq
        let x1 = (x0 + 1) % freq
        let y1 = (y0 + 1) % freq
        let tx = fx - floor(fx)
        let ty = fy - floor(fy)
        let ux = tx * tx * (3.0 - 2.0 * tx)
        let uy = ty * ty * (3.0 - 2.0 * ty)

        let v00 = hash01(x: x0, y: y0, seed: seed)
        let v10 = hash01(x: x1, y: y0, seed: seed)
        let v01 = hash01(x: x0, y: y1, seed: seed)
        let v11 = hash01(x: x1, y: y1, seed: seed)

        let a = v00 + (v10 - v00) * ux
        let b = v01 + (v11 - v01) * ux
        return a + (b - a) * uy
    }
}

// MARK: - SwiftUI Surface Grain & Lighting Overlays

public struct PurahMaterialGrainOverlay: View {
    public let texture: PurahSurfaceTextureSpec
    public let themeId: String
    public let isDark: Bool
    public let intensityScale: Double
    public let store: ThemePackStore?
    @Environment(\.displayScale) private var displayScale

    public init(
        texture: PurahSurfaceTextureSpec,
        themeId: String,
        isDark: Bool,
        intensityScale: Double = 1.0,
        store: ThemePackStore? = nil
    ) {
        self.texture = texture
        self.themeId = themeId
        self.isDark = isDark
        self.intensityScale = intensityScale
        self.store = store
    }

    public var body: some View {
        let clampedIntensity = min(max(texture.intensity * intensityScale, 0.0), 1.0)
        let clampedScale = min(max(texture.scale, 0.5), 2.0)
        if clampedIntensity > 0.001,
           let resolved = PurahMaterialTextureCache.shared.textureImage(
               for: texture,
               themeId: themeId,
               isDark: isDark,
               store: store
           ) {
            let opticalAlpha: Double = {
                if resolved.isBundledAsset {
                    return clampedIntensity
                }
                let baseAlpha: Double = switch texture.generator {
                case .none:
                    0.0
                case .anisotropicLinear:
                    0.036 + clampedIntensity * (isDark ? 0.088 : 0.098)
                case .organicFiber:
                    0.022 + clampedIntensity * (isDark ? 0.056 : 0.070)
                case .cellularEtch:
                    0.020 + clampedIntensity * (isDark ? 0.062 : 0.058)
                case .uniformGaussian:
                    0.012 + clampedIntensity * (isDark ? 0.028 : 0.026)
                }
                // Compensate for contrast compression of non-normal compositing blend modes
                // on extreme dark/light matte surfaces so procedural grain stays optically faithful.
                let blendGain: Double = switch (texture.blendMode, isDark) {
                case (.overlay, false):
                    texture.generator == .anisotropicLinear ? 3.4 : 2.1
                case (.overlay, true):
                    texture.generator == .anisotropicLinear ? 2.1 : 1.35
                case (.multiply, true):
                    2.8
                case (.multiply, false):
                    1.0
                case (.softLight, false):
                    // Soft-light compresses hardest on light matte surfaces; give the
                    // ceramic grain enough headroom to survive 8-bit display quantization.
                    6.0
                case (.softLight, true):
                    1.0
                case (.screen, false):
                    2.2
                case (.screen, true):
                    1.2
                }
                return min(1.0, baseAlpha * blendGain)
            }()

            let resolvedBlendMode: BlendMode = switch texture.blendMode {
            case .overlay: .overlay
            case .softLight: .softLight
            case .multiply: .multiply
            case .screen: .screen
            }

            Image(
                decorative: resolved.image,
                scale: max(displayScale, 1.0) / CGFloat(clampedScale)
            )
                .resizable(resizingMode: .tile)
                .opacity(opticalAlpha)
                .blendMode(resolvedBlendMode)
                .allowsHitTesting(false)
        }
    }
}

public struct PurahTopLightSheenOverlay: View {
    public let strength: Double
    public let isDark: Bool
    public let backdropMode: PurahThemeBackdropMode
    public let crispness: Double

    public init(
        strength: Double,
        isDark: Bool,
        backdropMode: PurahThemeBackdropMode,
        crispness: Double = 0.42
    ) {
        self.strength = strength
        self.isDark = isDark
        self.backdropMode = backdropMode
        self.crispness = crispness
    }

    public var body: some View {
        let s = min(max(strength, 0.0), 1.0)
        let clampedCrispness = min(max(crispness, 0.0), 1.0)
        if s > 0.001 {
            let topHighlightOpacity: Double = {
                switch (backdropMode, isDark) {
                case (.hudGlass, true): return 0.055 * s
                case (.hudGlass, false): return 0.14 * s
                case (.frostedMaterial, true): return 0.085 * s
                case (.frostedMaterial, false): return 0.16 * s
                case (.opaqueMatte, true): return 0.070 * s
                case (.opaqueMatte, false): return 0.22 * s
                }
            }()
            let bottomShadowOpacity: Double = isDark ? (0.14 * s) : (0.045 * s)
            let isCrispSpecular = clampedCrispness >= 0.72
            let useWarmMatteTint = backdropMode == .opaqueMatte && !isDark && !isCrispSpecular
            let topColor: Color = useWarmMatteTint ? Color(hex: "#FFFDF8") : Color.white
            let bottomColor: Color = useWarmMatteTint ? Color(hex: "#8E8068") : Color.black

            if isCrispSpecular {
                LinearGradient(
                    stops: [
                        .init(color: topColor.opacity(topHighlightOpacity * 0.55), location: 0.0),
                        .init(color: topColor.opacity(topHighlightOpacity * 1.15), location: 0.28),
                        .init(color: Color.clear, location: 0.54),
                        .init(color: bottomColor.opacity(bottomShadowOpacity), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .allowsHitTesting(false)
            } else {
                LinearGradient(
                    stops: [
                        .init(color: topColor.opacity(topHighlightOpacity), location: 0.0),
                        .init(color: Color.clear, location: 0.42),
                        .init(color: bottomColor.opacity(bottomShadowOpacity), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .allowsHitTesting(false)
            }
        }
    }
}
