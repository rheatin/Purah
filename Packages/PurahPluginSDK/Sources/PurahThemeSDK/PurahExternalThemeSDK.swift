// Sources/PurahUI/Resources/PurahExternalThemeSDK.swift
// Zero-dependency single-file SDK for Purah external theme surface renderers (C-ABI v1).
// Drop this file into your Swift Theme Package target — no dependency on PurahCore or PurahUI is required.

import AppKit
import SwiftUI
import Foundation

// MARK: - Theme SDK Version

/// Semantic version of the zero-dependency Purah Theme Swift SDK.
public enum PurahThemeSDKVersion {
    public static let current = "1.1.0"
}

// MARK: - Surface Slot & Edge Vocabulary

public enum PurahExternalSurfaceSlot: String, Codable, Sendable, CaseIterable, Hashable {
    case drawerContainer = "drawerContainer"
    case elevatedCard = "elevatedCard"
    case recessedWell = "recessedWell"
    case tactileButton = "tactileButton"
    case railBar = "railBar"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .drawerContainer
    }

    /// Bit position matching Purah's C-ABI slot mask contract.
    public var bitMask: UInt32 {
        switch self {
        case .drawerContainer: return 1 << 0
        case .elevatedCard: return 1 << 1
        case .recessedWell: return 1 << 2
        case .tactileButton: return 1 << 3
        case .railBar: return 1 << 4
        }
    }

    public static func mask(for slots: Set<PurahExternalSurfaceSlot>) -> UInt32 {
        slots.reduce(0) { $0 | $1.bitMask }
    }
}

public enum PurahExternalScreenEdge: String, Codable, Sendable, CaseIterable, Hashable {
    case left = "left"
    case right = "right"
    case top = "top"
    case bottom = "bottom"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .right
    }
}

// MARK: - Hex Color & Edge-Flush Drawer Shape Helpers

public extension Color {
    /// Parses `#RGB`, `#RRGGBB`, or `#RRGGBBAA` hex strings into sRGB `Color`.
    init(purahHex: String) {
        let trimmed = purahHex.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard [3, 6, 8].contains(cleaned.count),
              cleaned.allSatisfy(\.isHexDigit),
              let value = UInt64(cleaned, radix: 16) else {
            self.init(.sRGB, red: 0.0, green: 0.82, blue: 1.0, opacity: 1.0)
            return
        }
        switch cleaned.count {
        case 3:
            let r = Double((value >> 8) & 0xF) * 17.0 / 255.0
            let g = Double((value >> 4) & 0xF) * 17.0 / 255.0
            let b = Double(value & 0xF) * 17.0 / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
        default:
            self.init(.sRGB, red: 0.0, green: 0.82, blue: 1.0, opacity: 1.0)
        }
    }
}

/// Edge-flush drawer card outline matching Purah's physical screen-bezel geometry:
/// bezel-facing corners are square (`0pt`), floating corners use `cornerRadius`.
public struct PurahExternalDrawerShape: InsettableShape, Sendable {
    public let edge: PurahExternalScreenEdge?
    public let cornerRadius: CGFloat
    private let insetAmount: CGFloat

    public init(edge: PurahExternalScreenEdge?, cornerRadius: CGFloat, insetAmount: CGFloat = 0) {
        self.edge = edge
        self.cornerRadius = cornerRadius
        self.insetAmount = insetAmount
    }

    public func inset(by amount: CGFloat) -> PurahExternalDrawerShape {
        PurahExternalDrawerShape(
            edge: edge,
            cornerRadius: cornerRadius,
            insetAmount: insetAmount + amount
        )
    }

    public func path(in rect: CGRect) -> Path {
        let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard insetRect.width > 0, insetRect.height > 0 else { return Path() }
        let r = max(0, cornerRadius - insetAmount)
        let radii: RectangleCornerRadii
        switch edge {
        case .right:
            radii = RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: 0, topTrailing: 0)
        case .left:
            radii = RectangleCornerRadii(topLeading: 0, bottomLeading: 0, bottomTrailing: r, topTrailing: r)
        case .top:
            radii = RectangleCornerRadii(topLeading: 0, bottomLeading: r, bottomTrailing: r, topTrailing: 0)
        case .bottom:
            radii = RectangleCornerRadii(topLeading: r, bottomLeading: 0, bottomTrailing: 0, topTrailing: r)
        case nil:
            radii = RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r)
        }
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: insetRect)
    }
}

// MARK: - Surface Render Context

public struct PurahExternalSurfaceContext: Codable, Sendable, Equatable {
    public var themeId: String
    public var slot: PurahExternalSurfaceSlot
    public var width: CGFloat
    public var height: CGFloat
    public var cornerRadius: CGFloat
    public var edge: PurahExternalScreenEdge?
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

    public var size: CGSize { CGSize(width: width, height: height) }
    public var accentColor: Color { Color(purahHex: accentColorHex) }
    public var primaryInkColor: Color { Color(purahHex: primaryInkHex) }
    public var surfaceFillColor: Color { Color(purahHex: surfaceFillHex) }
    public var borderColor: Color { Color(purahHex: borderColorHex) }

    public var drawerShape: PurahExternalDrawerShape {
        PurahExternalDrawerShape(edge: edge, cornerRadius: cornerRadius)
    }

    public init(
        themeId: String,
        slot: PurahExternalSurfaceSlot,
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        edge: PurahExternalScreenEdge? = nil,
        isDark: Bool,
        isHovered: Bool = false,
        isPressed: Bool = false,
        isFocused: Bool = false,
        accentColorHex: String = "#00D1FF",
        primaryInkHex: String = "#FFFFFF",
        surfaceFillHex: String = "#141414",
        borderColorHex: String = "#FFFFFF",
        borderWidth: CGFloat = 1.0,
        glowStrength: Double = 0.0,
        seed: UInt64 = 0,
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.themeId = try c.decodeIfPresent(String.self, forKey: .themeId) ?? ""
        self.slot = try c.decodeIfPresent(PurahExternalSurfaceSlot.self, forKey: .slot) ?? .drawerContainer
        self.width = try c.decodeIfPresent(CGFloat.self, forKey: .width) ?? 0
        self.height = try c.decodeIfPresent(CGFloat.self, forKey: .height) ?? 0
        self.cornerRadius = try c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius) ?? 8
        self.edge = try c.decodeIfPresent(PurahExternalScreenEdge.self, forKey: .edge)
        self.isDark = try c.decodeIfPresent(Bool.self, forKey: .isDark) ?? true
        self.isHovered = try c.decodeIfPresent(Bool.self, forKey: .isHovered) ?? false
        self.isPressed = try c.decodeIfPresent(Bool.self, forKey: .isPressed) ?? false
        self.isFocused = try c.decodeIfPresent(Bool.self, forKey: .isFocused) ?? false
        self.accentColorHex = try c.decodeIfPresent(String.self, forKey: .accentColorHex) ?? "#00D1FF"
        self.primaryInkHex = try c.decodeIfPresent(String.self, forKey: .primaryInkHex) ?? "#FFFFFF"
        self.surfaceFillHex = try c.decodeIfPresent(String.self, forKey: .surfaceFillHex) ?? "#141414"
        self.borderColorHex = try c.decodeIfPresent(String.self, forKey: .borderColorHex) ?? "#FFFFFF"
        self.borderWidth = try c.decodeIfPresent(CGFloat.self, forKey: .borderWidth) ?? 1.0
        self.glowStrength = try c.decodeIfPresent(Double.self, forKey: .glowStrength) ?? 0.0
        self.seed = try c.decodeIfPresent(UInt64.self, forKey: .seed) ?? 0
        self.params = try c.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
    }

    public static func decode(from cString: UnsafePointer<CChar>) -> PurahExternalSurfaceContext? {
        let jsonString = String(cString: cString)
        guard let data = jsonString.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PurahExternalSurfaceContext.self, from: data)
    }
}

// MARK: - External Theme Renderer Protocol

@MainActor
public protocol PurahExternalThemeRenderer: Sendable {
    associatedtype UnderlayView: View = EmptyView
    associatedtype OverlayView: View = EmptyView

    /// Unique renderer identifier matching `surfaceSpec.renderer.rendererId`.
    nonisolated var id: String { get }

    /// Optional embedded `PurahThemePack` JSON string. When provided, Purah can
    /// import a standalone Swift Theme Package without a sibling `theme.json`.
    nonisolated var themePackJSON: String? { get }

    /// Surface slots for which `makeUnderlay(context:)` should be invoked.
    nonisolated var underlaySlots: Set<PurahExternalSurfaceSlot> { get }

    /// Surface slots for which `makeOverlay(context:)` should be invoked.
    nonisolated var overlaySlots: Set<PurahExternalSurfaceSlot> { get }

    @ViewBuilder func makeUnderlay(context: PurahExternalSurfaceContext) -> UnderlayView
    @ViewBuilder func makeOverlay(context: PurahExternalSurfaceContext) -> OverlayView
}

public extension PurahExternalThemeRenderer {
    nonisolated var themePackJSON: String? { nil }
    nonisolated var underlaySlots: Set<PurahExternalSurfaceSlot> { [] }
    nonisolated var overlaySlots: Set<PurahExternalSurfaceSlot> { [] }
}

public extension PurahExternalThemeRenderer where UnderlayView == EmptyView {
    func makeUnderlay(context: PurahExternalSurfaceContext) -> EmptyView {
        EmptyView()
    }
}

public extension PurahExternalThemeRenderer where OverlayView == EmptyView {
    func makeOverlay(context: PurahExternalSurfaceContext) -> EmptyView {
        EmptyView()
    }
}

// MARK: - Persistent C-String Pool & Observable Hosting Wrapper

private final class PurahExternalCStringPool: @unchecked Sendable {
    static let shared = PurahExternalCStringPool()
    private let lock = NSLock()
    private var entries: [String: UnsafeMutablePointer<CChar>] = [:]

    func intern(_ value: String) -> UnsafePointer<CChar> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = entries[value] {
            return UnsafePointer(existing)
        }
        let dup = strdup(value)!
        entries[value] = dup
        return UnsafePointer(dup)
    }
}

@MainActor
private final class PurahExternalSurfaceStateHolder: ObservableObject {
    @Published var context: PurahExternalSurfaceContext

    init(context: PurahExternalSurfaceContext) {
        self.context = context
    }
}

@MainActor
private protocol PurahExternalSurfaceUpdatable: AnyObject {
    func applyUpdatedContext(_ newContext: PurahExternalSurfaceContext)
}

private struct PurahExternalSurfaceContainerView<Content: View>: View {
    @ObservedObject var holder: PurahExternalSurfaceStateHolder
    let builder: @MainActor (PurahExternalSurfaceContext) -> Content

    var body: some View {
        builder(holder.context)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

private final class PurahExternalSurfaceHostingView<Content: View>:
    NSHostingView<PurahExternalSurfaceContainerView<Content>>,
    PurahExternalSurfaceUpdatable
{
    private let stateHolder: PurahExternalSurfaceStateHolder

    init(
        initialContext: PurahExternalSurfaceContext,
        builder: @escaping @MainActor (PurahExternalSurfaceContext) -> Content
    ) {
        let holder = PurahExternalSurfaceStateHolder(context: initialContext)
        self.stateHolder = holder
        super.init(rootView: PurahExternalSurfaceContainerView(holder: holder, builder: builder))
        self.sizingOptions = []
        self.translatesAutoresizingMaskIntoConstraints = true
        self.autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    @objc required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(*, unavailable)
    required init(rootView: PurahExternalSurfaceContainerView<Content>) {
        fatalError("init(rootView:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func applyUpdatedContext(_ newContext: PurahExternalSurfaceContext) {
        guard stateHolder.context != newContext else { return }
        stateHolder.context = newContext
    }
}

// MARK: - C-ABI Entry Point Bridge Helpers

/// Convenience bridge for exporting the Purah Theme C-ABI v1 symbols from a
/// Swift Theme Package.
///
/// Example exports in your package:
/// ```swift
/// private let renderer = MyThemeRenderer()
///
/// @_cdecl("purahThemeABIVersion")
/// public func purahThemeABIVersion() -> UnsafePointer<CChar> {
///     PurahExternalThemeBridge.abiVersion()
/// }
///
/// @_cdecl("purahThemeRendererId")
/// public func purahThemeRendererId() -> UnsafePointer<CChar> {
///     PurahExternalThemeBridge.rendererId(renderer)
/// }
///
/// @_cdecl("purahThemePackJSON")
/// public func purahThemePackJSON() -> UnsafePointer<CChar>? {
///     PurahExternalThemeBridge.themePackJSON(renderer)
/// }
///
/// @_cdecl("purahThemeSupportedOverlaySlotsMask")
/// public func purahThemeSupportedOverlaySlotsMask() -> UInt32 {
///     PurahExternalThemeBridge.overlayMask(renderer)
/// }
///
/// @_cdecl("purahThemeCreateSurfaceOverlayView")
/// @MainActor
/// public func purahThemeCreateSurfaceOverlayView(
///     _ contextJSON: UnsafePointer<CChar>
/// ) -> UnsafeMutableRawPointer? {
///     PurahExternalThemeBridge.createOverlayView(renderer, json: contextJSON)
/// }
///
/// @_cdecl("purahThemeUpdateSurfaceView")
/// @MainActor
/// public func purahThemeUpdateSurfaceView(
///     _ viewPtr: UnsafeMutableRawPointer,
///     _ contextJSON: UnsafePointer<CChar>
/// ) {
///     PurahExternalThemeBridge.updateView(viewPtr, json: contextJSON)
/// }
/// ```
public enum PurahExternalThemeBridge {
    public static func abiVersion() -> UnsafePointer<CChar> {
        PurahExternalCStringPool.shared.intern("1")
    }

    public static func rendererId<R: PurahExternalThemeRenderer>(_ renderer: R) -> UnsafePointer<CChar> {
        PurahExternalCStringPool.shared.intern(renderer.id)
    }

    public static func themePackJSON<R: PurahExternalThemeRenderer>(_ renderer: R) -> UnsafePointer<CChar>? {
        guard let json = renderer.themePackJSON, !json.isEmpty else { return nil }
        return PurahExternalCStringPool.shared.intern(json)
    }

    public static func underlayMask<R: PurahExternalThemeRenderer>(_ renderer: R) -> UInt32 {
        PurahExternalSurfaceSlot.mask(for: renderer.underlaySlots)
    }

    public static func overlayMask<R: PurahExternalThemeRenderer>(_ renderer: R) -> UInt32 {
        PurahExternalSurfaceSlot.mask(for: renderer.overlaySlots)
    }

    @MainActor
    public static func createUnderlayView<R: PurahExternalThemeRenderer>(
        _ renderer: R,
        json: UnsafePointer<CChar>
    ) -> UnsafeMutableRawPointer? {
        guard let context = PurahExternalSurfaceContext.decode(from: json),
              renderer.underlaySlots.contains(context.slot) else {
            return nil
        }
        let hostingView = PurahExternalSurfaceHostingView(initialContext: context) { ctx in
            renderer.makeUnderlay(context: ctx)
        }
        return Unmanaged.passRetained(hostingView as NSView).toOpaque()
    }

    @MainActor
    public static func createOverlayView<R: PurahExternalThemeRenderer>(
        _ renderer: R,
        json: UnsafePointer<CChar>
    ) -> UnsafeMutableRawPointer? {
        guard let context = PurahExternalSurfaceContext.decode(from: json),
              renderer.overlaySlots.contains(context.slot) else {
            return nil
        }
        let hostingView = PurahExternalSurfaceHostingView(initialContext: context) { ctx in
            renderer.makeOverlay(context: ctx)
        }
        return Unmanaged.passRetained(hostingView as NSView).toOpaque()
    }

    @MainActor
    public static func updateView(
        _ viewPtr: UnsafeMutableRawPointer,
        json: UnsafePointer<CChar>
    ) {
        guard let newContext = PurahExternalSurfaceContext.decode(from: json) else {
            return
        }
        let view = Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()
        if let updatable = view as? any PurahExternalSurfaceUpdatable {
            updatable.applyUpdatedContext(newContext)
        }
    }
}
