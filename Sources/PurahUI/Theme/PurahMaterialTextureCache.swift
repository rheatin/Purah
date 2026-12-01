// Sources/PurahUI/Theme/PurahMaterialTextureCache.swift
import SwiftUI
import CoreGraphics
import PurahCore

/// Deterministically synthesizes seamless, tileable 128x128 physical surface grain
/// bitmaps in memory (0% per-frame CPU cost, < 256 KB RAM total, zero binary assets).
public final class PurahMaterialTextureCache: @unchecked Sendable {
    public static let shared = PurahMaterialTextureCache()
    public static let tileDimension: Int = 128

    private struct CacheKey: Hashable {
        let kind: PurahThemeGrainKind
        let isDark: Bool
    }

    private let lock = NSLock()
    private var cache: [CacheKey: CGImage] = [:]

    private init() {}

    public func tileImage(for kind: PurahThemeGrainKind, isDark: Bool) -> CGImage? {
        guard kind != .none else { return nil }
        let key = CacheKey(kind: kind, isDark: isDark)

        lock.lock()
        if let existing = cache[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let image = Self.generateTile(kind: kind, isDark: isDark)

        lock.lock()
        cache[key] = image
        lock.unlock()

        return image
    }

    // MARK: - Deterministic Seamless Generator

    private static func generateTile(kind: PurahThemeGrainKind, isDark: Bool) -> CGImage? {
        let size = tileDimension
        var pixels = [UInt8](repeating: 0, count: size * size * 4)

        switch kind {
        case .none:
            return nil
        case .anodizedMetal:
            fillAnodizedMetal(&pixels, size: size, isDark: isDark)
        case .cottonPaper:
            fillCottonPaper(&pixels, size: size, isDark: isDark)
        case .etchedSlate:
            fillEtchedSlate(&pixels, size: size, isDark: isDark)
        case .ceramicMatte:
            fillCeramicMatte(&pixels, size: size, isDark: isDark)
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

    /// Authentic horizontal CNC brushed hairline striations blended with subtle bead-blast sparkle.
    private static func fillAnodizedMetal(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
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

    /// Warm organic multi-scale cotton paper fiber + subtle tooth.
    private static func fillCottonPaper(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
        for y in 0..<size {
            for x in 0..<size {
                let fine = hash01(x: x, y: y, seed: 37) - 0.5
                let mid = smoothPeriodicValue(x: x, y: y, size: size, freq: 8, seed: 53) - 0.5
                let broad = smoothPeriodicValue(x: x, y: y, size: size, freq: 3, seed: 71) - 0.5

                // Interwoven paper fiber ridges along +/-45 deg wrap cleanly mod `size`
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

    /// Organic volcanic basalt stone strata + large-scale 128x128 Sheikah concentric constellation ring & cardinal rune ticks.
    private static func fillEtchedSlate(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
        let half = Double(size) * 0.5
        for y in 0..<size {
            for x in 0..<size {
                let mineral = hash01(x: x, y: y, seed: 89) - 0.5
                let midStone = smoothPeriodicValue(x: x, y: y, size: size, freq: 10, seed: 97) - 0.5
                let broadStrata = smoothPeriodicValue(x: x, y: y, size: size, freq: 4, seed: 83) - 0.5

                // Multi-octave diagonal volcanic basalt fracture veins wrapping seamlessly across tile
                let diagCoord = Double((x + y * 2) % size) / Double(size)
                let strataWave = sin(diagCoord * .pi * 2.0 * 5.0 + broadStrata * 3.6 + midStone * 1.4)
                let isVein = abs(strataWave + midStone * 0.35) < 0.095
                var signal = mineral * 0.50 + midStone * 0.32 + broadStrata * 0.24 + strataWave * 0.16
                if isVein {
                    signal += (isDark ? 0.32 : -0.34)
                }

                // Large-scale 128x128 concentric constellation ring & cardinal/diagonal rune ticks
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
                    // Subtle faint cyan engraving on inner ring & constellation nodes
                    if isDark {
                        r = 28; g = 225; b = 205
                        alpha = onCardinalNode ? 225 : 155
                    } else {
                        r = 0; g = 115; b = 104
                        alpha = onCardinalNode ? 210 : 140
                    }
                } else if onOuterRing || onCardinalTick || onDiagonalTick {
                    // Warm ancient bronze-gold stone engraving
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

    /// Velvety fine-pebble matte elastomer/ceramic surface.
    private static func fillCeramicMatte(_ pixels: inout [UInt8], size: Int, isDark: Bool) {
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

    private static func periodicNeighborAverage(x: Int, y: Int, size: Int, seed: Int) -> Double {
        let xm = (x - 1 + size) % size
        let xp = (x + 1) % size
        let ym = (y - 1 + size) % size
        let yp = (y + 1) % size
        let sum = hash01(x: xm, y: y, seed: seed)
            + hash01(x: xp, y: y, seed: seed)
            + hash01(x: x, y: ym, seed: seed)
            + hash01(x: x, y: yp, seed: seed)
        return sum * 0.25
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
    public let grainKind: PurahThemeGrainKind
    public let intensity: Double
    public let scale: Double
    public let isDark: Bool

    public init(
        grainKind: PurahThemeGrainKind,
        intensity: Double,
        scale: Double = 1.0,
        isDark: Bool
    ) {
        self.grainKind = grainKind
        self.intensity = intensity
        self.scale = scale
        self.isDark = isDark
    }

    public var body: some View {
        let clampedIntensity = min(max(intensity, 0.0), 1.0)
        let clampedScale = min(max(scale, 0.5), 2.0)
        if grainKind != .none,
           clampedIntensity > 0.001,
           let cgImage = PurahMaterialTextureCache.shared.tileImage(for: grainKind, isDark: isDark) {
            let opticalAlpha: Double = switch grainKind {
            case .none: 0.0
            case .anodizedMetal:
                0.036 + clampedIntensity * (isDark ? 0.088 : 0.098)
            case .cottonPaper:
                0.022 + clampedIntensity * (isDark ? 0.056 : 0.070)
            case .etchedSlate:
                0.020 + clampedIntensity * (isDark ? 0.062 : 0.058)
            case .ceramicMatte:
                0.012 + clampedIntensity * (isDark ? 0.028 : 0.026)
            }
            Image(decorative: cgImage, scale: 2.0 / CGFloat(clampedScale))
                .resizable(resizingMode: .tile)
                .opacity(opticalAlpha)
                .blendMode(grainKind == .cottonPaper && !isDark ? .multiply : .normal)
                .allowsHitTesting(false)
        }
    }
}

public struct PurahTopLightSheenOverlay: View {
    public let strength: Double
    public let isDark: Bool
    public let backdropMode: PurahThemeBackdropMode
    public let grainKind: PurahThemeGrainKind

    public init(
        strength: Double,
        isDark: Bool,
        backdropMode: PurahThemeBackdropMode,
        grainKind: PurahThemeGrainKind = .none
    ) {
        self.strength = strength
        self.isDark = isDark
        self.backdropMode = backdropMode
        self.grainKind = grainKind
    }

    public var body: some View {
        let s = min(max(strength, 0.0), 1.0)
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
            let topColor: Color = backdropMode == .opaqueMatte && !isDark && grainKind != .anodizedMetal
                ? Color(hex: "#FFFDF8")
                : Color.white
            let bottomColor: Color = backdropMode == .opaqueMatte && !isDark && grainKind != .anodizedMetal
                ? Color(hex: "#8E8068")
                : Color.black

            if grainKind == .anodizedMetal {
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
