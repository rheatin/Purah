// Sources/PurahUI/Theme/PurahThemeSurfaceRenderer.swift
import SwiftUI
import PurahCore

/// Immutable render context passed to a `PurahThemeSurfaceRenderer` when painting
/// theme-owned underlay or overlay surface chrome on a UI slot.
public struct PurahThemeSurfaceRenderContext: Codable, Sendable, Equatable {
    public var themeId: String
    public var slot: PurahThemeSurfaceSlot
    public var width: CGFloat
    public var height: CGFloat
    public var cornerRadius: CGFloat
    public var edge: ScreenEdge?
    public var isDark: Bool
    public var isHovered: Bool
    public var isPressed: Bool
    public var isFocused: Bool
    public var accentColorHex: String
    public var primaryInkHex: String
    public var surfaceFillHex: String
    public var borderColorHex: String
    public var borderWidth: CGFloat
    public var glowStrength: Double
    public var seed: UInt64
    public var params: [String: String]

    public init(
        themeId: String,
        slot: PurahThemeSurfaceSlot,
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        edge: ScreenEdge? = nil,
        isDark: Bool,
        isHovered: Bool = false,
        isPressed: Bool = false,
        isFocused: Bool = false,
        accentColorHex: String,
        primaryInkHex: String,
        surfaceFillHex: String,
        borderColorHex: String,
        borderWidth: CGFloat,
        glowStrength: Double,
        seed: UInt64,
        params: [String: String] = [:]
    ) {
        self.themeId = themeId
        self.slot = slot
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.edge = edge
        self.isDark = isDark
        self.isHovered = isHovered
        self.isPressed = isPressed
        self.isFocused = isFocused
        self.accentColorHex = accentColorHex
        self.primaryInkHex = primaryInkHex
        self.surfaceFillHex = surfaceFillHex
        self.borderColorHex = borderColorHex
        self.borderWidth = borderWidth
        self.glowStrength = glowStrength
        self.seed = seed
        self.params = params
    }

    public static func deterministicSeed(themeId: String, slot: PurahThemeSurfaceSlot) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "\(themeId):\(slot.rawValue)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

/// Pluggable surface chrome renderer interface implemented by built-in aesthetic
/// renderers (such as `SheikahRuneSurfaceRenderer`) and external theme renderers.
@MainActor
public protocol PurahThemeSurfaceRenderer: Sendable {
    nonisolated var id: String { get }
    func rendersCustomChrome(for slot: PurahThemeSurfaceSlot) -> Bool
    func makeSurfaceUnderlay(context: PurahThemeSurfaceRenderContext) -> AnyView?
    func makeSurfaceOverlay(context: PurahThemeSurfaceRenderContext) -> AnyView?
}

public extension PurahThemeSurfaceRenderer {
    func rendersCustomChrome(
        for slot: PurahThemeSurfaceSlot,
        placement: PurahSurfaceChromePlacement
    ) -> Bool {
        rendersCustomChrome(for: slot)
    }

    func makeSurfaceUnderlay(context: PurahThemeSurfaceRenderContext) -> AnyView? {
        nil
    }

    func makeSurfaceOverlay(context: PurahThemeSurfaceRenderContext) -> AnyView? {
        nil
    }
}

/// Central registry mapping renderer identifiers declared in
/// `PurahThemeRendererBinding.rendererId` to live `PurahThemeSurfaceRenderer` instances.
@MainActor
public final class ThemeRendererRegistry {
    public static let shared = ThemeRendererRegistry()

    private var renderers: [String: any PurahThemeSurfaceRenderer] = [:]
    private var builtInRendererIds: Set<String> = []

    public init() {
        registerBuiltIn(SheikahRuneSurfaceRenderer())
    }

    public func register(_ renderer: any PurahThemeSurfaceRenderer) {
        let trimmed = renderer.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !isBuiltInRenderer(id: trimmed) else { return }
        renderers[trimmed] = renderer
    }

    private func registerBuiltIn(_ renderer: any PurahThemeSurfaceRenderer) {
        register(renderer)
        builtInRendererIds.insert(renderer.id)
    }

    public func isBuiltInRenderer(id: String) -> Bool {
        builtInRendererIds.contains(id)
    }

    public func unregister(id: String) {
        guard !isBuiltInRenderer(id: id) else { return }
        renderers.removeValue(forKey: id)
    }

    public func renderer(for id: String?) -> (any PurahThemeSurfaceRenderer)? {
        guard let id, !id.isEmpty else { return nil }
        return renderers[id]
    }
}

public enum PurahSurfaceChromePlacement: Sendable {
    case underlay
    case overlay
}

/// Host wrapper that invokes an active `PurahThemeSurfaceRenderer` for a slot.
///
/// Fast-path $O(1)$ zero-overhead skip: when the active theme binds no renderer or the
/// registered renderer returns `rendersCustomChrome(for: slot) == false`, inserts
/// `EmptyView` with zero `GeometryReader` allocation.
/// Output is unconditionally wrapped in `.allowsHitTesting(false)` to guarantee
/// 100% click-through preservation.
public struct PurahSurfaceCustomChromeLayer: View {
    public let tokens: PurahSurfaceTokens
    public let slot: PurahThemeSurfaceSlot
    public let placement: PurahSurfaceChromePlacement
    public let cornerRadius: CGFloat
    public let edge: ScreenEdge?
    public let isHovered: Bool
    public let isPressed: Bool
    public let isFocused: Bool
    public let accentColor: Color?
    public let surfaceFillHex: String?
    public let glowStrengthOverride: Double?

    public init(
        tokens: PurahSurfaceTokens,
        slot: PurahThemeSurfaceSlot,
        placement: PurahSurfaceChromePlacement,
        cornerRadius: CGFloat,
        edge: ScreenEdge? = nil,
        isHovered: Bool = false,
        isPressed: Bool = false,
        isFocused: Bool = false,
        accentColor: Color? = nil,
        surfaceFillHex: String? = nil,
        glowStrengthOverride: Double? = nil
    ) {
        self.tokens = tokens
        self.slot = slot
        self.placement = placement
        self.cornerRadius = cornerRadius
        self.edge = edge
        self.isHovered = isHovered
        self.isPressed = isPressed
        self.isFocused = isFocused
        self.accentColor = accentColor
        self.surfaceFillHex = surfaceFillHex
        self.glowStrengthOverride = glowStrengthOverride
    }

    public var body: some View {
        if let binding = tokens.surfaceSpec.renderer,
           let renderer = ThemeRendererRegistry.shared.renderer(for: binding.rendererId),
           renderer.rendersCustomChrome(for: slot, placement: placement) {
            GeometryReader { proxy in
                let size = proxy.size
                if size.width > 0.5 && size.height > 0.5 {
                    let context = makeContext(size: size, binding: binding)
                    switch placement {
                    case .underlay:
                        if let underlay = renderer.makeSurfaceUnderlay(context: context) {
                            underlay
                                .frame(width: size.width, height: size.height)
                        }
                    case .overlay:
                        if let overlay = renderer.makeSurfaceOverlay(context: context) {
                            overlay
                                .frame(width: size.width, height: size.height)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
            .id("\(renderer.id):\(slot.rawValue):\(placement)")
        }
    }

    private func makeContext(
        size: CGSize,
        binding: PurahThemeRendererBinding
    ) -> PurahThemeSurfaceRenderContext {
        let variant = tokens.variant
        let resolvedAccentHex = accentColor?.toHex() ?? variant.primaryAccentHex
        let resolvedFillHex: String = surfaceFillHex ?? {
            switch slot {
            case .drawerContainer: return variant.drawerFillHex
            case .elevatedCard: return variant.cardFillHex
            case .recessedWell: return variant.surface3Hex
            case .tactileButton: return variant.controlElevatedFillHex
            case .railBar: return resolvedAccentHex
            }
        }()
        let resolvedGlow = glowStrengthOverride ?? (variant.glowEnabled ? variant.glowStrength : 0.0)

        return PurahThemeSurfaceRenderContext(
            themeId: tokens.themeId,
            slot: slot,
            width: size.width,
            height: size.height,
            cornerRadius: cornerRadius,
            edge: edge,
            isDark: tokens.isDark,
            isHovered: isHovered,
            isPressed: isPressed,
            isFocused: isFocused,
            accentColorHex: resolvedAccentHex,
            primaryInkHex: variant.primaryInkHex,
            surfaceFillHex: resolvedFillHex,
            borderColorHex: variant.hairlineBorderHex,
            borderWidth: CGFloat(tokens.geometry.borderWidth),
            glowStrength: resolvedGlow,
            seed: PurahThemeSurfaceRenderContext.deterministicSeed(themeId: tokens.themeId, slot: slot),
            params: binding.params
        )
    }
}
