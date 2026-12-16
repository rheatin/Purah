// Sources/PurahUI/Plugins/DynamicABIPodPlugin.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import PurahCore

@MainActor
private enum PurahABIJSON {
    static let encoder = JSONEncoder()
    static let sortedEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    static let decoder = JSONDecoder()
}

// MARK: - Native AppKit View Bridge for ABI-Independent Dynamic Plugins

private final class PurahFlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Hard-clamped host container for external plugin body views.
///
/// On macOS 14+, `NSView.clipsToBounds` defaults to `false`, and when an
/// `NSHostingView` is compressed below its SwiftUI root view's `fittingSize`,
/// it centers the overflowing root view vertically — bleeding upward over the
/// host's drawer header and downward through the card's bottom padding.
///
/// This container enforces two invariants:
/// 1. `clipsToBounds = true` + `layer.masksToBounds = true` at the container
///    boundary so plugin drawing can never escape the body slot.
/// 2. The inner `NSHostingView` is always given `height = max(bounds.height, fittingH)`
///    inside a flipped, zero-chrome scroll viewport (`y = 0` at top), so it
///    never vertically centers an oversized view and remains scrollable when
///    the pod is shorter than the plugin's content.
private final class PurahClampedPluginContainerView: NSView {
    private let scrollView = NSScrollView()
    private let documentContainer = PurahFlippedDocumentView()
    let hostedView: NSView
    private var didInitialScrollToTop = false
    private var didScheduleScrollViewRecheck = false

    override var isFlipped: Bool { true }

    init(hostedView: NSView) {
        self.hostedView = hostedView
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.wantsLayer = true
        scrollView.clipsToBounds = true
        scrollView.layer?.masksToBounds = true
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.clipsToBounds = true
        scrollView.contentView.layer?.masksToBounds = true

        documentContainer.wantsLayer = true
        documentContainer.clipsToBounds = true
        documentContainer.layer?.masksToBounds = true

        hostedView.wantsLayer = true
        hostedView.clipsToBounds = true
        hostedView.layer?.masksToBounds = true
        hostedView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostedView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        documentContainer.addSubview(hostedView)
        scrollView.documentView = documentContainer
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Detects whether the hosted SwiftUI/AppKit plugin view already contains
    /// its own vertically scrollable `NSScrollView` (e.g. SwiftUI `ScrollView(.vertical)`
    /// or `List`). Wrapping a second outer vertical `NSScrollView` around an
    /// inner one stretched to `fittingSize.height` causes the inner scroll view
    /// to swallow trackpad events and rubber-band without scrolling.
    private static func containsNestedVerticalScrollView(in view: NSView) -> Bool {
        for subview in view.subviews {
            if let nested = subview as? NSScrollView {
                // Distinguish vertical/bidirectional scroll views (including SwiftUI
                // `ScrollView(.vertical, showsIndicators: false)`) from horizontal-only
                // carousels, where SwiftUI disables vertical elasticity (`== .none`).
                let docSize = nested.documentView?.frame.size ?? .zero
                let clipSize = nested.contentView.bounds.size
                let isHorizontalOnly = nested.verticalScrollElasticity == .none
                    && !nested.hasVerticalScroller
                    && docSize.height <= clipSize.height + 1
                if !isHorizontalOnly {
                    return true
                }
            }
            if containsNestedVerticalScrollView(in: subview) {
                return true
            }
        }
        return false
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        let targetWidth = max(bounds.width, 1)
        let hasNestedScroll = Self.containsNestedVerticalScrollView(in: hostedView)

        if hasNestedScroll {
            // Let the plugin's own vertical ScrollView own scrolling inside the
            // exact viewport bounds — never stretch it to `fittingSize.height`.
            if scrollView.hasVerticalScroller {
                scrollView.hasVerticalScroller = false
            }
            if scrollView.verticalScrollElasticity != .none {
                scrollView.verticalScrollElasticity = .none
            }
            documentContainer.frame = NSRect(x: 0, y: 0, width: targetWidth, height: bounds.height)
            hostedView.frame = documentContainer.bounds
            scrollView.contentView.scroll(to: .zero)
        } else {
            if !scrollView.hasVerticalScroller {
                scrollView.hasVerticalScroller = true
            }
            if scrollView.verticalScrollElasticity != .automatic {
                scrollView.verticalScrollElasticity = .automatic
            }
            hostedView.frame.size.width = targetWidth
            // Avoid synchronous `hostedView.layoutSubtreeIfNeeded()` inside `layout()`:
            // when `PurahClampedPluginContainerView` is laid out inside an outer
            // `NSHostingView`, forcing a nested `NSHostingView.layout()` can re-enter
            // SwiftUI's `AttributeGraph` update pass and abort with `SIGABRT`.
            let fittingH = hostedView.fittingSize.height
            let contentH = max(bounds.height, fittingH)
            documentContainer.frame = NSRect(x: 0, y: 0, width: targetWidth, height: contentH)
            hostedView.frame = documentContainer.bounds
            if !didInitialScrollToTop && bounds.height > 0 {
                didInitialScrollToTop = true
                scrollView.contentView.scroll(to: .zero)
            }
            // SwiftUI may materialize its internal `NSScrollView` during the first
            // layout pass of `hostedView` (which happens right after this `layout()`).
            // Re-check once on the next turn so nested scroll views immediately switch
            // to viewport-bound sizing without requiring a window resize.
            if !didScheduleScrollViewRecheck && bounds.height > 0 {
                didScheduleScrollViewRecheck = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if Self.containsNestedVerticalScrollView(in: self.hostedView) {
                        self.needsLayout = true
                    }
                }
            }
        }
    }
}

struct HostedPluginNSView: NSViewRepresentable {
    let makeView: () -> (view: NSView, pointer: UnsafeMutableRawPointer?)?
    let payload: PurahABIContextPayload
    let updateFn: (@convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void)?
    let isIntrinsicSized: Bool
    let isSettingsView: Bool

    @MainActor
    final class Coordinator {
        var mountedPointer: UnsafeMutableRawPointer?
        var lastSentPayload: PurahABIContextPayload?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    func makeNSView(context: Context) -> NSView {
        guard let mounted = makeView() else {
            DiagnosticLogger.shared.warn("PluginABI", "Plugin view factory returned nil for \(payload.pluginId); will retry on next update")
            PluginDiagnosticConsole.shared.record(
                pluginId: payload.pluginId,
                level: .warning,
                source: "viewFactory",
                message: "Plugin view factory returned nil; will retry on next context update."
            )
            return NSView()
        }
        context.coordinator.mountedPointer = mounted.pointer
        context.coordinator.lastSentPayload = payload
        let view = mounted.view
        if isIntrinsicSized || isSettingsView {
            view.wantsLayer = true
            view.clipsToBounds = true
            view.layer?.masksToBounds = true
            return view
        }
        return PurahClampedPluginContainerView(hostedView: view)
    }

    /// Push the new context into the plugin's own view when the serialized
    /// payload has actually changed.
    ///
    /// Without this the factory ran exactly once and the plugin never learned
    /// that the drawer expanded, the pod got pinned, the theme switched, or the
    /// width changed — every later render produced a fresh NSHostingView that
    /// SwiftUI threw away. Deduplicating by sorted-key JSON prevents update
    /// storms on hover/telemetry ticks.
    @MainActor
    func updateNSView(_ nsView: NSView, context: Context) {
        if context.coordinator.mountedPointer == nil, nsView.subviews.isEmpty, let mounted = makeView() {
            context.coordinator.mountedPointer = mounted.pointer
            let child = mounted.view
            child.frame = nsView.bounds
            if isIntrinsicSized || isSettingsView {
                child.autoresizingMask = [.width, .height]
                nsView.addSubview(child)
            } else {
                let container = PurahClampedPluginContainerView(hostedView: child)
                container.frame = nsView.bounds
                container.autoresizingMask = [.width, .height]
                nsView.addSubview(container)
            }
            nsView.needsLayout = true
            return
        }
        guard context.coordinator.lastSentPayload != payload else { return }
        guard let json = payload.encodedSortedJSONString() else { return }
        context.coordinator.lastSentPayload = payload
        if let container = nsView as? PurahClampedPluginContainerView {
            container.needsLayout = true
        }
        guard let updateFn, let pointer = context.coordinator.mountedPointer else { return }
        json.withCString { updateFn(pointer, $0) }
    }

    @MainActor
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.mountedPointer = nil
        coordinator.lastSentPayload = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        if isSettingsView {
            let width = max(1, proposal.width ?? 400)
            let hostedView = (nsView as? PurahClampedPluginContainerView)?.hostedView ?? nsView
            // Never call `layoutSubtreeIfNeeded()` on a nested `NSHostingView`
            // synchronously inside `sizeThatFits`: the outer SwiftUI `ViewGraph`
            // is mid-update, so re-entering `NSHostingView.layout()` aborts with
            // `AG::precondition_failure` in `AG::Graph::value_set`.
            let fitting = hostedView.fittingSize
            let height = fitting.height.isFinite && fitting.height > 0 ? fitting.height : 120
            return CGSize(width: width, height: height)
        }
        if isIntrinsicSized {
            let fitting = nsView.fittingSize
            guard fitting.width > 0 && fitting.height > 0 else { return nil }
            return fitting
        }
        let targetView = (nsView as? PurahClampedPluginContainerView)?.hostedView ?? nsView
        let fitting = targetView.fittingSize
        let width = proposal.width ?? (fitting.width > 0 ? fitting.width : 280)
        // When hosted inside a fixed-height drawer card (`proposal.height` is
        // finite), strictly accept the proposed body height so the plugin can
        // never push or overlap the host's header row. When hosted inside an
        // unconstrained ScrollView (e.g. plugin settings page where
        // `proposal.height == nil`), report the plugin's natural fitting height.
        let height: CGFloat
        if let proposedH = proposal.height, proposedH.isFinite {
            height = max(0, proposedH)
        } else {
            height = fitting.height > 0 ? fitting.height : 200
        }
        return CGSize(width: max(0, width), height: height)
    }
}

// MARK: - C-ABI Context Payload

public struct PurahABIThemeSurfaceSpec: Codable, Equatable, Sendable {
    public let recessedFillStyle: String
    public let sheenSpecularCrispness: Double
    public let cardOuterShadows: [PurahShadowLayerSpec]
    public let cardInnerShadows: [PurahShadowLayerSpec]
    public let cardStrokes: [PurahStrokePassSpec]
    public let wellInnerShadows: [PurahShadowLayerSpec]
    public let wellStrokes: [PurahStrokePassSpec]
    public let buttonOuterShadows: [PurahShadowLayerSpec]
    public let buttonStrokes: [PurahStrokePassSpec]
    public let kinematics: PurahPressKinematicsSpec

    public init(
        recessedFillStyle: String = PurahRecessedFillStyle.darkenedCutout.rawValue,
        sheenSpecularCrispness: Double = 0.42,
        cardOuterShadows: [PurahShadowLayerSpec] = [],
        cardInnerShadows: [PurahShadowLayerSpec] = [],
        cardStrokes: [PurahStrokePassSpec] = [],
        wellInnerShadows: [PurahShadowLayerSpec] = [],
        wellStrokes: [PurahStrokePassSpec] = [],
        buttonOuterShadows: [PurahShadowLayerSpec] = [],
        buttonStrokes: [PurahStrokePassSpec] = [],
        kinematics: PurahPressKinematicsSpec = .default
    ) {
        self.recessedFillStyle = recessedFillStyle
        self.sheenSpecularCrispness = sheenSpecularCrispness
        self.cardOuterShadows = cardOuterShadows
        self.cardInnerShadows = cardInnerShadows
        self.cardStrokes = cardStrokes
        self.wellInnerShadows = wellInnerShadows
        self.wellStrokes = wellStrokes
        self.buttonOuterShadows = buttonOuterShadows
        self.buttonStrokes = buttonStrokes
        self.kinematics = kinematics
    }

    public init(from spec: PurahThemeSurfaceSpec) {
        self.init(
            recessedFillStyle: spec.recessedFillStyle.rawValue,
            sheenSpecularCrispness: spec.sheenSpecularCrispness,
            cardOuterShadows: spec.cardOuterShadows,
            cardInnerShadows: spec.cardInnerShadows,
            cardStrokes: spec.cardStrokes,
            wellInnerShadows: spec.wellInnerShadows,
            wellStrokes: spec.wellStrokes,
            buttonOuterShadows: spec.buttonOuterShadows,
            buttonStrokes: spec.buttonStrokes,
            kinematics: spec.kinematics
        )
    }
}

public struct PurahABIThemeTokens: Codable, Equatable, Sendable {
    public let themeId: String
    public let materialPreset: String
    public let borderStyle: String
    public let typographyStyle: String
    public let surface0Hex: String
    public let cardFillHex: String
    public let cardFillOpacity: Double
    public let controlFillHex: String
    public let controlFillOpacity: Double
    public let hairlineBorderHex: String
    public let hairlineBorderOpacity: Double
    public let primaryInkHex: String
    public let secondaryInkHex: String
    public let primaryAccentHex: String
    public let warningAccentHex: String
    public let dangerAccentHex: String
    public let successAccentHex: String
    public let cardRadius: Double
    public let controlRadius: Double
    public let borderWidth: Double
    public let displayFontFamily: String?
    public let bodyFontFamily: String?
    public let monoFontFamily: String?
    public let cjkFontFamily: String?
    public let titleTracking: Double
    public let labelTracking: Double
    public let uppercaseSectionLabels: Bool
    // Additive ABI v2 surface physics & tactile tokens (optional so v1 JSON decodes cleanly)
    public let backdropMode: String?
    public let grainKind: String?
    public let grainIntensity: Double?
    public let topLightSheenStrength: Double?
    public let elevatedSpecularStrength: Double?
    public let elevatedBottomShadowStrength: Double?
    public let recessedInnerShadowStrength: Double?
    public let railFinish: String?
    public let specularBorderHex: String?
    public let specularBorderOpacity: Double?
    public let controlElevatedFillHex: String?
    public let controlElevatedFillOpacity: Double?
    // Additive ABI v3 orthogonal parametric surface spec (optional so v1/v2 JSON decodes cleanly)
    public let surfaceSpec: PurahABIThemeSurfaceSpec?

    public init(
        themeId: String,
        materialPreset: String,
        borderStyle: String,
        typographyStyle: String,
        surface0Hex: String,
        cardFillHex: String,
        cardFillOpacity: Double,
        controlFillHex: String,
        controlFillOpacity: Double,
        hairlineBorderHex: String,
        hairlineBorderOpacity: Double,
        primaryInkHex: String,
        secondaryInkHex: String,
        primaryAccentHex: String,
        warningAccentHex: String,
        dangerAccentHex: String,
        successAccentHex: String,
        cardRadius: Double,
        controlRadius: Double,
        borderWidth: Double,
        displayFontFamily: String?,
        bodyFontFamily: String?,
        monoFontFamily: String?,
        cjkFontFamily: String?,
        titleTracking: Double,
        labelTracking: Double,
        uppercaseSectionLabels: Bool,
        backdropMode: String? = nil,
        grainKind: String? = nil,
        grainIntensity: Double? = nil,
        topLightSheenStrength: Double? = nil,
        elevatedSpecularStrength: Double? = nil,
        elevatedBottomShadowStrength: Double? = nil,
        recessedInnerShadowStrength: Double? = nil,
        railFinish: String? = nil,
        specularBorderHex: String? = nil,
        specularBorderOpacity: Double? = nil,
        controlElevatedFillHex: String? = nil,
        controlElevatedFillOpacity: Double? = nil,
        surfaceSpec: PurahABIThemeSurfaceSpec? = nil
    ) {
        self.themeId = themeId
        self.materialPreset = materialPreset
        self.borderStyle = borderStyle
        self.typographyStyle = typographyStyle
        self.surface0Hex = surface0Hex
        self.cardFillHex = cardFillHex
        self.cardFillOpacity = cardFillOpacity
        self.controlFillHex = controlFillHex
        self.controlFillOpacity = controlFillOpacity
        self.hairlineBorderHex = hairlineBorderHex
        self.hairlineBorderOpacity = hairlineBorderOpacity
        self.primaryInkHex = primaryInkHex
        self.secondaryInkHex = secondaryInkHex
        self.primaryAccentHex = primaryAccentHex
        self.warningAccentHex = warningAccentHex
        self.dangerAccentHex = dangerAccentHex
        self.successAccentHex = successAccentHex
        self.cardRadius = cardRadius
        self.controlRadius = controlRadius
        self.borderWidth = borderWidth
        self.displayFontFamily = displayFontFamily
        self.bodyFontFamily = bodyFontFamily
        self.monoFontFamily = monoFontFamily
        self.cjkFontFamily = cjkFontFamily
        self.titleTracking = titleTracking
        self.labelTracking = labelTracking
        self.uppercaseSectionLabels = uppercaseSectionLabels
        self.backdropMode = backdropMode
        self.grainKind = grainKind
        self.grainIntensity = grainIntensity
        self.topLightSheenStrength = topLightSheenStrength
        self.elevatedSpecularStrength = elevatedSpecularStrength
        self.elevatedBottomShadowStrength = elevatedBottomShadowStrength
        self.recessedInnerShadowStrength = recessedInnerShadowStrength
        self.railFinish = railFinish
        self.specularBorderHex = specularBorderHex
        self.specularBorderOpacity = specularBorderOpacity
        self.controlElevatedFillHex = controlElevatedFillHex
        self.controlElevatedFillOpacity = controlElevatedFillOpacity
        self.surfaceSpec = surfaceSpec
    }

    @MainActor
    public static func resolve(
        pack: PurahThemePack? = nil,
        isDark: Bool
    ) -> PurahABIThemeTokens {
        let tokens = pack.map {
            PurahSurfaceTokens(themePack: $0, colorScheme: isDark ? .dark : .light)
        } ?? ThemeManager.shared.surfaceTokens(for: isDark ? .dark : .light)
        let pack = tokens.themePack
        let variant = tokens.variant
        let physics = pack.physics
        let resolvedSpec = tokens.surfaceSpec
        return PurahABIThemeTokens(
            themeId: pack.id,
            materialPreset: pack.materialPreset.rawValue,
            borderStyle: pack.borderStyle.rawValue,
            typographyStyle: pack.typographyStyle.rawValue,
            surface0Hex: variant.surface0Hex,
            cardFillHex: variant.cardFillHex,
            cardFillOpacity: variant.cardFillOpacity,
            controlFillHex: variant.controlFillHex,
            controlFillOpacity: variant.controlFillOpacity,
            hairlineBorderHex: variant.hairlineBorderHex,
            hairlineBorderOpacity: variant.hairlineBorderOpacity,
            primaryInkHex: variant.primaryInkHex,
            secondaryInkHex: variant.secondaryInkHex,
            primaryAccentHex: variant.primaryAccentHex,
            warningAccentHex: variant.warningAccentHex,
            dangerAccentHex: variant.dangerAccentHex,
            successAccentHex: variant.successAccentHex,
            cardRadius: pack.geometry.cardRadius,
            controlRadius: pack.geometry.controlRadius,
            borderWidth: pack.geometry.borderWidth,
            displayFontFamily: pack.typography.displayFontFamily,
            bodyFontFamily: pack.typography.bodyFontFamily,
            monoFontFamily: pack.typography.monoFontFamily,
            cjkFontFamily: pack.typography.cjkFontFamily,
            titleTracking: pack.typography.titleTracking,
            labelTracking: pack.typography.labelTracking,
            uppercaseSectionLabels: pack.typography.uppercaseSectionLabels,
            backdropMode: physics.backdropMode.rawValue,
            grainKind: physics.grainKind.rawValue,
            grainIntensity: physics.grainIntensity,
            topLightSheenStrength: physics.topLightSheenStrength,
            elevatedSpecularStrength: physics.elevatedSpecularStrength,
            elevatedBottomShadowStrength: physics.elevatedBottomShadowStrength,
            recessedInnerShadowStrength: physics.recessedInnerShadowStrength,
            railFinish: physics.railFinish.rawValue,
            specularBorderHex: variant.specularBorderHex,
            specularBorderOpacity: variant.specularBorderOpacity,
            controlElevatedFillHex: variant.controlElevatedFillHex,
            controlElevatedFillOpacity: variant.controlElevatedFillOpacity,
            surfaceSpec: PurahABIThemeSurfaceSpec(from: resolvedSpec)
        )
    }
}

public struct PurahABIContextPayload: Codable, Equatable, Sendable {
    public let pluginId: String
    /// The ABI generation of the host that produced this payload.
    ///
    /// A plugin can be older than the host or newer than it. Without this
    /// field the only way to tell was to probe for a symbol and guess.
    public let hostABIVersion: String
    /// Capability names this host actually implements, from
    /// `PurahPluginABI.capabilities`. Branch on these, not on the version.
    public let capabilities: [String]
    public let edge: String            // "left" or "right"
    public let railWidth: Double
    public let slotHeight: Double
    public let drawerWidth: Double
    public let isExpanded: Bool
    public let isPinned: Bool
    public let isDark: Bool
    public let accentColorHex: String
    public let storageDirectoryPath: String

    /// Sub-item ids the stepped container is currently showing. A "+N more"
    /// overview must exclude these or it repeats what is already on the rail.
    public let visibleSubItemIds: [String]
    /// Whether the pod is currently in stepped (chips) mode. Lets a plugin
    /// render a different drawer without guessing from its own state.
    public let isDecomposed: Bool
    /// Theme surface colours, so a plugin drawer can follow the active palette
    /// instead of only reacting to light/dark.
    public let paletteStyle: String
    public let primaryAccentHex: String
    public let borderColorHex: String

    /// Which of the permissions this plugin declared are actually granted.
    /// A dylib plugin has no other way to learn this: it cannot read TCC, and
    /// the host is the only party that may raise the prompt.
    public let grantedPermissions: [String]
    public let theme: PurahABIThemeTokens?
    /// Active stepped sub-item id when building a context-menu payload for a
    /// chip; `nil` for composite pod calls.
    public let subItemId: String?

    public init(
        pluginId: String,
        hostABIVersion: String = PurahPluginABI.current,
        capabilities: [String] = PurahPluginABI.capabilities,
        edge: String,
        railWidth: Double,
        slotHeight: Double,
        drawerWidth: Double,
        isExpanded: Bool,
        isPinned: Bool,
        isDark: Bool,
        accentColorHex: String,
        storageDirectoryPath: String,
        visibleSubItemIds: [String] = [],
        isDecomposed: Bool = false,
        paletteStyle: String = "native",
        primaryAccentHex: String = "#00D1FF",
        borderColorHex: String = "#888888",
        grantedPermissions: [String] = [],
        theme: PurahABIThemeTokens? = nil,
        subItemId: String? = nil
    ) {
        self.pluginId = pluginId
        self.hostABIVersion = hostABIVersion
        self.capabilities = capabilities
        self.edge = edge
        self.railWidth = railWidth
        self.slotHeight = slotHeight
        self.drawerWidth = drawerWidth
        self.isExpanded = isExpanded
        self.isPinned = isPinned
        self.isDark = isDark
        self.accentColorHex = accentColorHex
        self.storageDirectoryPath = storageDirectoryPath
        self.visibleSubItemIds = visibleSubItemIds
        self.isDecomposed = isDecomposed
        self.paletteStyle = paletteStyle
        self.primaryAccentHex = primaryAccentHex
        self.borderColorHex = borderColorHex
        self.grantedPermissions = grantedPermissions
        self.theme = theme
        self.subItemId = subItemId
    }

    /// Pre-encoded form for `updateNSView`, which has no `withCString` scope.
    @MainActor
    public var jsonString: String {
        guard let data = try? PurahABIJSON.encoder.encode(self),
              let json = String(data: data, encoding: .utf8) else { return "{}" }
        return json
    }

    @MainActor
    public func encodedSortedJSONString() -> String? {
        guard let data = try? PurahABIJSON.sortedEncoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @MainActor
    public func withJSONCString<R>(_ body: (UnsafePointer<CChar>) -> R) -> R? {
        guard let jsonString = encodedSortedJSONString() else {
            return nil
        }
        return jsonString.withCString(body)
    }

    @MainActor
    public static func resolvedIsDark() -> Bool {
        let theme = ThemeManager.shared
        if let fixed = theme.activeThemePack.fixedAppearanceMode {
            return fixed == .dark
        }
        switch theme.appearanceMode {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            let name = NSApplication.shared.effectiveAppearance.name
            return name == .darkAqua
                || name == .vibrantDark
                || name == .accessibilityHighContrastDarkAqua
                || name == .accessibilityHighContrastVibrantDark
        }
    }

    @MainActor
    public static func from(
        context: PurahPluginContext,
        subItemId: String? = nil
    ) -> PurahABIContextPayload {
        let isDark = resolvedIsDark()
        let hex = context.accentColor.toHex() ?? "#00D1FF"
        let storagePath = PurahPluginFileStorage(pluginId: context.pod.id).rootDirectory.path
        return PurahABIContextPayload(
            pluginId: context.pod.id,
            edge: context.edge == .left ? "left" : "right",
            railWidth: Double(context.railWidth),
            slotHeight: Double(context.slotHeight),
            drawerWidth: Double(context.drawerWidth),
            isExpanded: context.isExpanded,
            isPinned: context.isPinned,
            isDark: isDark,
            accentColorHex: hex,
            storageDirectoryPath: storagePath,
            visibleSubItemIds: Array(context.visibleSubItemIds),
            isDecomposed: context.store.isPodDecomposed(context.pod.id),
            paletteStyle: context.palette.style.rawValue,
            primaryAccentHex: context.palette.primaryAccent.toHex() ?? "#00D1FF",
            borderColorHex: context.palette.borderColor.toHex() ?? "#888888",
            grantedPermissions: Self.resolvedGrantedPermissions(pluginId: context.pod.id),
            theme: PurahABIThemeTokens.resolve(isDark: isDark),
            subItemId: subItemId
        )
    }

    /// The host answers this, never the plugin: a dylib cannot read TCC.
    @MainActor
    private static func resolvedGrantedPermissions(pluginId: String) -> [String] {
        (PluginRegistry.shared.manifest(for: pluginId)?.permissions ?? [])
            .filter { PermissionManager.shared.status(for: $0).isGranted }
            .map(\.rawValue)
    }

    @MainActor
    public static func from(store: PurahWorkspaceStore, pluginId: String) -> PurahABIContextPayload {
        let isDark = resolvedIsDark()
        let pod = store.pods.first(where: { $0.id == pluginId })
        let edgeStr = (pod?.edge ?? .right) == .left ? "left" : "right"
        let hex = ThemeManager.shared.resolvedPodHex(for: pluginId, store: store, isDark: isDark)
        let storagePath = PurahPluginFileStorage(pluginId: pluginId).rootDirectory.path
        let palette = ThemeManager.shared.palette
        return PurahABIContextPayload(
            pluginId: pluginId,
            edge: edgeStr,
            railWidth: Double(store.railWidth),
            slotHeight: 60.0,
            drawerWidth: Double(pod?.drawerWidth ?? 320.0),
            isExpanded: store.activePodId == pluginId,
            isPinned: store.isItemPinned(id: pluginId),
            isDark: isDark,
            accentColorHex: hex,
            storageDirectoryPath: storagePath,
            visibleSubItemIds: [],
            isDecomposed: store.isPodDecomposed(pluginId),
            paletteStyle: palette.style.rawValue,
            primaryAccentHex: palette.primaryAccent.toHex() ?? "#00D1FF",
            borderColorHex: palette.borderColor.toHex() ?? "#888888",
            grantedPermissions: resolvedGrantedPermissions(pluginId: pluginId),
            theme: PurahABIThemeTokens.resolve(isDark: isDark)
        )
    }

    /// Payload for load-time questions (the decomposed policy) that must be
    /// answered before any pod or store exists. Values are neutral rather than
    /// absent so the plugin's decoder sees the shape it expects.
    @MainActor
    public static func forLoadTime(pluginId: String) -> PurahABIContextPayload {
        let isDark = resolvedIsDark()
        return PurahABIContextPayload(
            pluginId: pluginId,
            edge: "right",
            railWidth: 8,
            slotHeight: 60,
            drawerWidth: 320,
            isExpanded: false,
            isPinned: false,
            isDark: isDark,
            accentColorHex: "#00D1FF",
            storageDirectoryPath: PurahPluginFileStorage(pluginId: pluginId).rootDirectory.path,
            theme: PurahABIThemeTokens.resolve(isDark: isDark)
        )
    }
}

// MARK: - C-ABI Host Action Callback
public typealias PurahABIHostActionCallback = @convention(c) @Sendable (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>?) -> Void

@MainActor
public struct DynamicABIHostBridge: Sendable {
    private let _handleAction: @MainActor @Sendable (String, String, String?) -> Void
    private let _registerStore: @MainActor @Sendable (PurahWorkspaceStore, String) -> Void
    private let _cacheSteppedItems: @MainActor @Sendable ([PurahPluginSubItem], String) -> Void
    private let _cachedSteppedItems: @MainActor @Sendable (String) -> [PurahPluginSubItem]
    private let _clearTrackedAlerts: @MainActor @Sendable (String) -> Void

    public init(
        handleAction: @escaping @MainActor @Sendable (String, String, String?) -> Void,
        registerStore: @escaping @MainActor @Sendable (PurahWorkspaceStore, String) -> Void,
        cacheSteppedItems: @escaping @MainActor @Sendable ([PurahPluginSubItem], String) -> Void,
        cachedSteppedItems: @escaping @MainActor @Sendable (String) -> [PurahPluginSubItem],
        clearTrackedAlerts: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self._handleAction = handleAction
        self._registerStore = registerStore
        self._cacheSteppedItems = cacheSteppedItems
        self._cachedSteppedItems = cachedSteppedItems
        self._clearTrackedAlerts = clearTrackedAlerts
    }

    public func handleAction(_ pluginId: String, _ action: String, _ payload: String?) {
        _handleAction(pluginId, action, payload)
    }

    public func registerStore(_ store: PurahWorkspaceStore, for pluginId: String) {
        _registerStore(store, pluginId)
    }

    public func cacheSteppedItems(_ items: [PurahPluginSubItem], for pluginId: String) {
        _cacheSteppedItems(items, pluginId)
    }

    public func cachedSteppedItems(for pluginId: String) -> [PurahPluginSubItem] {
        _cachedSteppedItems(pluginId)
    }

    public func clearTrackedAlerts(for pluginId: String) {
        _clearTrackedAlerts(pluginId)
    }

    public static func live() -> DynamicABIHostBridge {
        DynamicABIHostBridge(
            handleAction: { pluginId, action, payload in
                PluginDynamicLoader.shared.handleExternalPluginAction(pluginId: pluginId, action: action, payload: payload)
            },
            registerStore: { store, pluginId in
                PluginDynamicLoader.shared.registerStore(store, for: pluginId)
            },
            cacheSteppedItems: { items, pluginId in
                PluginDynamicLoader.shared.cacheSteppedItems(items, for: pluginId)
            },
            cachedSteppedItems: { pluginId in
                PluginDynamicLoader.shared.cachedSteppedItems(for: pluginId)
            },
            clearTrackedAlerts: { pluginId in
                PluginDynamicLoader.shared.clearTrackedExternalAlerts(for: pluginId)
            }
        )
    }
}

public func purahHostActionBridgeDispatcher(
    pluginIdPtr: UnsafePointer<CChar>,
    actionPtr: UnsafePointer<CChar>,
    payloadPtr: UnsafePointer<CChar>?
) {
    let pluginId = autoreleasepool { String(cString: pluginIdPtr) }
    let action = autoreleasepool { String(cString: actionPtr) }
    let payload = payloadPtr.map { pointer in
        autoreleasepool { String(cString: pointer) }
    }
    if Thread.isMainThread {
        MainActor.assumeIsolated {
            DynamicABIHostBridge.live().handleAction(pluginId, action, payload)
        }
    } else {
        Task { @MainActor in
            DynamicABIHostBridge.live().handleAction(pluginId, action, payload)
        }
    }
}

// MARK: - Dynamic ABI Pod Plugin
@MainActor
@Observable
public final class DynamicABIPodPlugin: PurahPodPlugin, ExternalLoadedPluginControllable {
    @ObservationIgnored public nonisolated let manifest: PurahPluginManifest

    public private(set) var renderRevision: UInt64 = 0

    @ObservationIgnored private let railBarStateFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?

    @ObservationIgnored private let makeDrawerViewWithContextFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer)?
    @ObservationIgnored private let makeSettingsViewWithContextFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer)?
    @ObservationIgnored private let onMountFn: (@convention(c) () -> Void)?
    @ObservationIgnored private let onUnmountFn: (@convention(c) () -> Void)?

    // Stepped (per-sub-item chips) capability. A plugin that exports no stepped
    // symbols simply has no stepped mode, which is what the host already does
    // for any plugin that reports `[.composite]`.
    @ObservationIgnored private let steppedItemsFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let makeSteppedDrawerViewFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?)?
    @ObservationIgnored private let makeSteppedRowAccessoryFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?)?
    @ObservationIgnored private let makeOverviewDrawerContentFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?)?
    @ObservationIgnored private let decomposedPolicyFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let settingsSchemaJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let onSettingChangedFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void)?
    @ObservationIgnored private let headerAccessoryJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let headerTrailingItemsJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let onHeaderActionFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void)?
    @ObservationIgnored private let dynamicBarColorFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let dynamicAccentColorFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?

    @ObservationIgnored private let activityStateFn: (@convention(c) () -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let contextMenuItemsJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let onContextMenuActionFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void)?
    @ObservationIgnored private let acknowledgeAllAlertsFn: (@convention(c) () -> Void)?

    /// `purahUpdateContext(view, contextJSON)` — pushes a new payload into a
    /// view the plugin already created.
    @ObservationIgnored private let updateViewFn: (@convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void)?
    /// `purahOnRailBarTapWithContext(contextJSON, subItemId) -> Int32`.
    /// Non-zero means the plugin handled the tap and the host should not
    /// haptic + expand on its behalf.
    @ObservationIgnored private let onRailTapWithContextFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32)?
    /// `purahOnPollingTick(contextJSON)` — the host owns the timer.
    @ObservationIgnored private let onPollingTickFn: (@convention(c) (UnsafePointer<CChar>) -> Void)?

    /// `purahHandleAIResponse(requestId, answer, error)` — how an answer to an
    /// `askAI` bridge call gets back into the plugin. Answers are asynchronous,
    /// and the bridge itself is fire-and-forget, so this is the return leg.
    @ObservationIgnored private let aiResponseFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void)?

    /// Optional additive C-ABI hooks for the Open Plugin <-> AI Capability Bridge.
    @ObservationIgnored private let getAIContextFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let getAIActionsFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    @ObservationIgnored private let executeAIActionFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?

    /// `purahHandoffTargetsJSON(contextJSON) -> JSON` — optional dynamic handoff targets.
    @ObservationIgnored private let handoffTargetsFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)?
    /// `purahReceiveHandoff(contextJSON, targetId, payloadJSON) -> Int32` — non-zero means handled.
    @ObservationIgnored private let receiveHandoffFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32)?
    @ObservationIgnored private let declaredHandoffTargets: [PurahHandoffTarget]?

    /// Fallback when the plugin declares no stepped policy. Matches the host's
    /// standard composite policy so an ABI plugin without one behaves exactly
    /// like a plugin that never opted into stepped mode.
    @ObservationIgnored private let declaredDecomposedPolicy: PurahDecomposedPolicy?
    @ObservationIgnored private let hostBridge: DynamicABIHostBridge

    public init(
        manifest: PurahPluginManifest,
        railBarStateFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        makeDrawerViewWithContextFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer)? = nil,
        makeSettingsViewWithContextFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer)? = nil,
        onMountFn: (@convention(c) () -> Void)? = nil,
        onUnmountFn: (@convention(c) () -> Void)? = nil,
        steppedItemsFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        makeSteppedDrawerViewFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?)? = nil,
        makeSteppedRowAccessoryFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?)? = nil,
        makeOverviewDrawerContentFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?)? = nil,
        decomposedPolicyFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        settingsSchemaJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        onSettingChangedFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void)? = nil,
        headerAccessoryJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        headerTrailingItemsJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        onHeaderActionFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void)? = nil,
        dynamicBarColorFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        dynamicAccentColorFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        activityStateFn: (@convention(c) () -> UnsafePointer<CChar>?)? = nil,
        contextMenuItemsJSONFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        onContextMenuActionFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void)? = nil,
        acknowledgeAllAlertsFn: (@convention(c) () -> Void)? = nil,
        updateViewFn: (@convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void)? = nil,
        onRailTapWithContextFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32)? = nil,
        onPollingTickFn: (@convention(c) (UnsafePointer<CChar>) -> Void)? = nil,
        aiResponseFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void)? = nil,
        getAIContextFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        getAIActionsFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        executeAIActionFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        handoffTargetsFn: (@convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?)? = nil,
        receiveHandoffFn: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32)? = nil,
        declaredHandoffTargets: [PurahHandoffTarget]? = nil,
        declaredDecomposedPolicy: PurahDecomposedPolicy? = nil,
        hostBridge: DynamicABIHostBridge = .live()
    ) {
        self.manifest = manifest
        self.railBarStateFn = railBarStateFn
        self.makeDrawerViewWithContextFn = makeDrawerViewWithContextFn
        self.makeSettingsViewWithContextFn = makeSettingsViewWithContextFn
        self.onMountFn = onMountFn
        self.onUnmountFn = onUnmountFn
        self.steppedItemsFn = steppedItemsFn
        self.makeSteppedDrawerViewFn = makeSteppedDrawerViewFn
        self.makeSteppedRowAccessoryFn = makeSteppedRowAccessoryFn
        self.makeOverviewDrawerContentFn = makeOverviewDrawerContentFn
        self.decomposedPolicyFn = decomposedPolicyFn
        self.settingsSchemaJSONFn = settingsSchemaJSONFn
        self.onSettingChangedFn = onSettingChangedFn
        self.headerAccessoryJSONFn = headerAccessoryJSONFn
        self.headerTrailingItemsJSONFn = headerTrailingItemsJSONFn
        self.onHeaderActionFn = onHeaderActionFn
        self.dynamicBarColorFn = dynamicBarColorFn
        self.dynamicAccentColorFn = dynamicAccentColorFn
        self.activityStateFn = activityStateFn
        self.contextMenuItemsJSONFn = contextMenuItemsJSONFn
        self.onContextMenuActionFn = onContextMenuActionFn
        self.acknowledgeAllAlertsFn = acknowledgeAllAlertsFn
        self.updateViewFn = updateViewFn
        self.onRailTapWithContextFn = onRailTapWithContextFn
        self.onPollingTickFn = onPollingTickFn
        self.aiResponseFn = aiResponseFn
        self.getAIContextFn = getAIContextFn
        self.getAIActionsFn = getAIActionsFn
        self.executeAIActionFn = executeAIActionFn
        self.handoffTargetsFn = handoffTargetsFn
        self.receiveHandoffFn = receiveHandoffFn
        self.declaredHandoffTargets = declaredHandoffTargets
        self.declaredDecomposedPolicy = declaredDecomposedPolicy
        self.hostBridge = hostBridge
    }

    public func bumpRenderRevision() {
        renderRevision &+= 1
    }

    /// Hands one answer back to the plugin that asked. Called on the main
    /// actor; the C strings only live for the duration of the call, which is
    /// the plugin's job to copy before returning.
    func deliverAIResponse(requestId: String, answer: String?, error: String?) {
        guard let fn = aiResponseFn else { return }
        requestId.withCString { id in
            if let answer {
                answer.withCString { fn(id, $0, nil) }
            } else {
                (error ?? "The AI Assistant returned no answer.").withCString { fn(id, nil, $0) }
            }
        }
    }

    /// External plugins never draw arbitrary views on the 8pt edge rail.
    /// Instead, the host renders the composite rail bar from `purahRailBarStateJSON`
    /// (or defaults to a solid pill in the plugin's dynamic/accent color).
    private func recordDiagnostic(
        level: PluginDiagnosticLevel,
        source: String,
        message: String
    ) {
        PluginDiagnosticConsole.shared.record(
            pluginId: manifest.id,
            level: level,
            source: source,
            message: message
        )
    }

    private func decodeABIJSON<T: Decodable>(
        _ type: T.Type,
        from json: String,
        source: String
    ) -> T? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let data = trimmed.data(using: .utf8) else {
            recordDiagnostic(level: .error, source: source, message: "Returned non-UTF8 JSON payload.")
            return nil
        }
        do {
            return try PurahABIJSON.decoder.decode(T.self, from: data)
        } catch {
            recordDiagnostic(
                level: .error,
                source: source,
                message: "Failed to decode \(T.self) JSON: \(error.localizedDescription)"
            )
            return nil
        }
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        _ = renderRevision
        hostBridge.registerStore(context.store, for: manifest.id)
        let defaultColor = dynamicBarColor(context: context) ?? context.accentColor
        guard let railBarStateFn else {
            return .solid(color: defaultColor, hasContent: true)
        }
        let payload = PurahABIContextPayload.from(context: context)
        guard let json = payload.withJSONCString({ cStr -> String? in
            guard let out = railBarStateFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil else {
            return .solid(color: defaultColor, hasContent: true)
        }
        guard let state = decodeABIJSON(PurahABIRailBarState.self, from: json, source: "railBarState") else {
            return .solid(color: defaultColor, hasContent: true)
        }

        return state.toDescriptor(defaultColor: defaultColor, pluginId: manifest.id)
    }

    public func makeRailBarView(context: PurahPluginContext) -> AnyView {
        hostBridge.registerStore(context.store, for: manifest.id)
        return AnyView(PurahHostRailBarView(descriptor: railBarDescriptor(context: context), context: context))
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        hostBridge.registerStore(context.store, for: manifest.id)
        let payload = PurahABIContextPayload.from(context: context)
        if let fnWithContext = makeDrawerViewWithContextFn {
            return hosted(
                payload: payload,
                makeView: {
                    guard let pointer = payload.withJSONCString({ fnWithContext($0) }) else { return nil }
                    return (
                        Unmanaged<NSView>.fromOpaque(pointer).takeRetainedValue(),
                        pointer
                    )
                }
            )
        }
        return AnyView(EmptyView())
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        hostBridge.registerStore(store, for: manifest.id)
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)

        var customSettingsView: AnyView?
        if let fnWithContext = makeSettingsViewWithContextFn {
            customSettingsView = hosted(
                payload: payload,
                isSettingsView: true,
                makeView: {
                    guard let pointer = payload.withJSONCString({ fnWithContext($0) }) else { return nil }
                    return (
                        Unmanaged<NSView>.fromOpaque(pointer).takeRetainedValue(),
                        pointer
                    )
                }
            )
        }

        let hasSchema = settingsSchemaJSONFn != nil
        if hasSchema {
            let declarativeView = PurahDeclarativeSettingsView(
                store: store,
                sectionsProvider: { [weak self, weak store] in
                    guard let self, let store else { return [] }
                    return self.settingsSections(store: store)
                },
                onSettingChanged: { [weak self, weak store] key, val in
                    guard let self, let store else { return }
                    self.onSettingChanged(key: key, value: val, store: store)
                }
            )
            if let custom = customSettingsView {
                return AnyView(
                    VStack(alignment: .leading, spacing: 14) {
                        declarativeView
                        custom
                    }
                )
            }
            return AnyView(declarativeView)
        }

        return customSettingsView
    }

    public func settingsSections(store: PurahWorkspaceStore) -> [PurahPluginSettingSection] {
        guard let settingsSchemaJSONFn else { return [] }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        guard let json = payload.withJSONCString({ cStr -> String? in
            guard let out = settingsSchemaJSONFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil else { return [] }
        return decodeABIJSON([PurahPluginSettingSection].self, from: json, source: "settingsSchema") ?? []
    }

    public func onSettingChanged(key: String, value: String, store: PurahWorkspaceStore) {
        guard let onSettingChangedFn else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        payload.withJSONCString { cStr in
            key.withCString { kStr in
                value.withCString { vStr in
                    onSettingChangedFn(cStr, kStr, vStr)
                }
            }
        }
        store.invalidateLayoutCache()
        store.onWindowsRebuildNeeded?()
    }

    public func headerAccessory(context: PurahPluginContext) -> PurahHeaderAccessoryDescriptor? {
        _ = renderRevision
        guard let headerAccessoryJSONFn else { return nil }
        hostBridge.registerStore(context.store, for: manifest.id)
        let payload = PurahABIContextPayload.from(context: context)
        guard let json = payload.withJSONCString({ cStr -> String? in
            guard let out = headerAccessoryJSONFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil else { return nil }
        return decodeABIJSON(PurahHeaderAccessoryDescriptor.self, from: json, source: "headerAccessory")
    }

    public func headerTrailingItems(context: PurahPluginContext) -> [PurahHeaderTrailingItem] {
        _ = renderRevision
        guard let headerTrailingItemsJSONFn else { return [] }
        hostBridge.registerStore(context.store, for: manifest.id)
        let payload = PurahABIContextPayload.from(context: context)
        guard let json = payload.withJSONCString({ cStr -> String? in
            guard let out = headerTrailingItemsJSONFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil else { return [] }
        return decodeABIJSON([PurahHeaderTrailingItem].self, from: json, source: "headerTrailingItems") ?? []
    }

    public func onHeaderAction(actionId: String, context: PurahPluginContext) {
        guard let onHeaderActionFn else { return }
        hostBridge.registerStore(context.store, for: manifest.id)
        let payload = PurahABIContextPayload.from(context: context)
        payload.withJSONCString { cStr in
            actionId.withCString { aStr in
                onHeaderActionFn(cStr, aStr)
            }
        }
        context.store.invalidateLayoutCache()
        context.store.onWindowsRebuildNeeded?()
    }

    public func makeHeaderAccessoryView(context: PurahPluginContext) -> AnyView? {
        if let descriptor = headerAccessory(context: context) {
            return AnyView(PurahHostHeaderAccessoryView(descriptor: descriptor, context: context) { [weak self] actionId in
                self?.onHeaderAction(actionId: actionId, context: context)
            })
        }
        return nil
    }

    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        let items = headerTrailingItems(context: context)
        if !items.isEmpty {
            return AnyView(PurahHostHeaderTrailingView(items: items, context: context) { [weak self] actionId in
                self?.onHeaderAction(actionId: actionId, context: context)
            })
        }
        return nil
    }

    private func hosted(
        payload: PurahABIContextPayload,
        isIntrinsicSized: Bool = false,
        isSettingsView: Bool = false,
        makeView: @escaping () -> (view: NSView, pointer: UnsafeMutableRawPointer?)?
    ) -> AnyView {
        AnyView(HostedPluginNSView(
            makeView: makeView,
            payload: payload,
            updateFn: updateViewFn,
            isIntrinsicSized: isIntrinsicSized,
            isSettingsView: isSettingsView
        ))
    }

    /// Rail tap with the clicked chip's identity, so a stepped plugin can tell
    /// which item was hit (and act without the host force-opening the drawer).
    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        hostBridge.registerStore(context.store, for: manifest.id)

        if let fn = onRailTapWithContextFn {
            let payload = PurahABIContextPayload.from(context: context)
            let handled = payload.withJSONCString { cStr -> Bool in
                let idString = subItemId ?? ""
                return idString.withCString { idPtr in
                    // Non-zero return = the plugin handled the tap itself and
                    // does not want the host's default haptic + expand.
                    fn(cStr, idPtr) != 0
                }
            } ?? false
            if handled { return }
            context.performHaptic(.levelChange)
            context.requestExpand()
            return
        }

        context.performHaptic(.levelChange)
        context.requestExpand()
    }

    public func onMount(store: PurahWorkspaceStore) {
        hostBridge.registerStore(store, for: manifest.id)
        onMountFn?()
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        onUnmountFn?()
    }

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        CGFloat(manifest.defaultDrawerWidth)
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds.resolve(
            declaredMinimum: manifest.minimumDrawerWidth.map { CGFloat($0) },
            declaredMaximum: manifest.maximumDrawerWidth.map { CGFloat($0) },
            defaultWidth: CGFloat(manifest.defaultDrawerWidth)
        )
    }

    // MARK: - Declared dimensions (manifest-driven)

    /// The manifest declares the composite drawer's ergonomic range. The host
    /// clamps the floor to the >= 120pt rule and guarantees a real expansion
    /// range, so a plugin cannot flatten its own tier ladder.
    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        guard !isDecomposed(store: store) else {
            return decomposedPolicy(store: store)
                .calculateMinimumHeight(activeCount: subItemCount(store: store))
        }
        let declared = manifest.minimumDrawerHeight.map { CGFloat($0) }
        return max(declared ?? 120.0, 120.0)
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        let floor = minimumDrawerHeight(store: store)
        guard !isDecomposed(store: store) else {
            return max(floor, floor * 1.5)
        }
        let declared = manifest.preferredDrawerHeight.map { CGFloat($0) }
        // A preferred height equal to the floor removes the hover-expansion
        // range entirely (Adaptive Tier Principle), so keep at least 24pt.
        return max(declared ?? (floor * 1.5), floor + 24.0)
    }

    public func steppedDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        guard makeSteppedRowAccessoryFn != nil else { return nil }
        return max(280.0, CGFloat(manifest.defaultDrawerWidth))
    }

    // MARK: - Decomposition state

    /// Composite-bar ↔ stepped-chips is user state, persisted by the store so
    /// it survives restarts and the host can offer the same toggle it offers
    /// built-ins. When the user has never touched it, the *plugin* decides via
    /// the manifest's `defaultDecomposed` — the base never assumes a plugin
    /// wants chips just because it can render them. Absent that declaration
    /// the fallback is composite.
    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        guard steppedItemsFn != nil else { return false }
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return store.externalPodDecomposed(manifest.id) ?? manifest.defaultDecomposed ?? false
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        store.setExternalPodDecomposed(manifest.id, decomposed)
    }

    // MARK: - Pinned children

    /// Answered from the loader's cached chip list rather than a new ABI
    /// symbol: the host already knows which sub-item ids belong to this pod.
    /// Without it, pinning a third-party chip would not keep the canvas wide
    /// enough to hold its open drawer.
    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        hostBridge
            .cachedSteppedItems(for: manifest.id)
            .contains { store.isItemPinned(id: $0.id) }
    }

    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        hostBridge
            .cachedSteppedItems(for: manifest.id)
            .contains { $0.id == itemId }
    }

    // MARK: - Host-driven polling

    /// The registry owns the timer, so disabling the pod, unmounting it or
    /// freezing the rails stops the ticks. Plugins must not run their own.
    public var preferredPollingInterval: TimeInterval? {
        guard onPollingTickFn != nil, let interval = manifest.pollingInterval, interval > 0 else {
            return nil
        }
        return max(interval, PurahPluginManifest.minimumPollingInterval)
    }

    public func onPollingTick(store: PurahWorkspaceStore) async {
        guard let fn = onPollingTickFn else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        payload.withJSONCString { cStr in fn(cStr) }
    }

    // MARK: - Stepped mode

    /// A dynamic plugin has a stepped mode exactly when it can list its
    /// sub-items — the container asks for items first and renders chips from
    /// them, so exporting only the drawer factory would produce nothing.
    public var supportedDrawerModes: Set<PurahDrawerMode> {
        steppedItemsFn == nil ? [.composite] : [.composite, .stepped]
    }

    public var decomposedPolicy: PurahDecomposedPolicy {
        declaredDecomposedPolicy ?? .standardComposite
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        _ = renderRevision
        guard let steppedItemsFn else { return [] }
        let payload = PurahABIContextPayload.from(context: context)
        guard let json = payload.withJSONCString({ cStr -> String? in
            guard let out = steppedItemsFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil else { return [] }

        let decoded = decodeABIJSON([PurahABISubItem].self, from: json, source: "steppedItems") ?? []
        let items = decoded.map { $0.toSubItem() }
        hostBridge.cacheSteppedItems(items, for: manifest.id)
        return items
    }

    /// The layout engine asks for a sub-item count while the drawer is closed,
    /// when there is no `PurahPluginContext` to hand the plugin. The count
    /// therefore comes from the last render, cached by the loader. A cold start
    /// reports 0 — the same answer a plugin with no sub-items gives — and
    /// self-corrects on the first render, which is also when the container
    /// decides whether to show chips at all.
    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        hostBridge.cachedSteppedItems(for: manifest.id).count
    }

    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        let items = hostBridge.cachedSteppedItems(for: manifest.id)
        guard items.indices.contains(index) else { return nil }
        return items[index].id
    }

    /// External plugins never own the stepped card shell (`makeSteppedDrawerView`
    /// is always `nil`). Instead, the host renders the stepped row (26pt icon
    /// block, title, badge, subtitle, optional row accessory, gear/pin) and
    /// only displays the plugin's body content below the row when the chip's
    /// body height is at least 48pt.
    public func steppedDrawerMinimumBodyHeight(subItemId: String) -> CGFloat {
        makeSteppedDrawerViewFn == nil ? .infinity : 48.0
    }

    public func makeSteppedRowAccessory(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId),
              let fn = makeSteppedRowAccessoryFn else { return nil }
        guard ownsSubItemId(subItemId, store: context.store) else { return nil }
        let payload = PurahABIContextPayload.from(context: context)
        return hosted(
            payload: payload,
            isIntrinsicSized: true,
            makeView: {
                guard let pointer = payload.withJSONCString({
                    cStr in
                    subItemId.withCString { fn(cStr, $0) }
                }) else { return nil }
                guard let mountedPointer = pointer else { return nil }
                return (
                    Unmanaged<NSView>.fromOpaque(mountedPointer).takeRetainedValue(),
                    mountedPointer
                )
            }
        )
    }

    public func makeSteppedDrawerContent(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId) else { return nil }
        guard ownsSubItemId(subItemId, store: context.store) else { return nil }
        if let fn = makeSteppedDrawerViewFn {
            let payload = PurahABIContextPayload.from(context: context)
            return hosted(
                payload: payload,
                makeView: {
                    guard let pointer = payload.withJSONCString({
                        cStr in
                        subItemId.withCString { fn(cStr, $0) }
                    }) else { return nil }
                    guard let mountedPointer = pointer else { return nil }
                    return (
                        Unmanaged<NSView>.fromOpaque(mountedPointer).takeRetainedValue(),
                        mountedPointer
                    )
                }
            )
        }
        guard ownsSubItemId(subItemId, store: context.store) else { return nil }
        return AnyView(EmptyView())
    }

    public func makeOverviewDrawerContent(context: PurahPluginContext) -> AnyView? {
        guard let fn = makeOverviewDrawerContentFn else { return nil }
        let payload = PurahABIContextPayload.from(context: context)
        return hosted(
            payload: payload,
            makeView: {
                    guard let pointer = payload.withJSONCString({ fn($0) }) else { return nil }
                    guard let mountedPointer = pointer else { return nil }
                return (
                    Unmanaged<NSView>.fromOpaque(mountedPointer).takeRetainedValue(),
                    mountedPointer
                )
            }
        )
    }

    // MARK: - Dynamic telemetry color

    public var usesAdaptiveTelemetryColor: Bool { dynamicBarColorFn != nil }

    public func dynamicBarColor(context: PurahPluginContext) -> Color? {
        _ = renderRevision
        guard let dynamicBarColorFn else { return nil }
        let payload = PurahABIContextPayload.from(context: context)
        let hex = payload.withJSONCString { cStr -> String? in
            guard let out = dynamicBarColorFn(cStr) else { return nil }
            let value = autoreleasepool { String(cString: out) }
            return value.isEmpty ? nil : value
        } ?? nil
        return hex.flatMap { Color(hex: $0) }
    }

    public func dynamicAccentColor(store: PurahWorkspaceStore?) -> Color? {
        _ = renderRevision
        guard let dynamicAccentColorFn, let store else { return nil }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        let hex = payload.withJSONCString { cStr -> String? in
            guard let out = dynamicAccentColorFn(cStr) else { return nil }
            let value = autoreleasepool { String(cString: out) }
            return value.isEmpty ? nil : value
        } ?? nil
        return hex.flatMap { Color(hex: $0) }
    }

    public func activity(store: PurahWorkspaceStore) -> PurahPodActivity {
        _ = renderRevision
        guard let activityStateFn, let out = activityStateFn() else {
            return .idle
        }
        let raw = autoreleasepool { String(cString: out) }
        guard let decoded = PurahABIActivityState.decode(raw) else {
            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                recordDiagnostic(
                    level: .warning,
                    source: "activityState",
                    message: "Unrecognized activity state '\(raw)'; falling back to idle."
                )
            }
            return .idle
        }
        return decoded.podActivity
    }

    public func acknowledgeAllAlerts(context: PurahPluginContext) {
        hostBridge.registerStore(context.store, for: manifest.id)
        hostBridge.clearTrackedAlerts(for: manifest.id)
        context.store.setPluginAlert(id: manifest.id, isAlerting: false)
        context.store.acknowledgeAllAlerts(forPodId: manifest.id)
        acknowledgeAllAlertsFn?()
    }

    func contextMenuItems(contextPayload: PurahABIContextPayload) -> [PurahABIMenuItem] {
        guard let contextMenuItemsJSONFn else { return [] }
        guard let json = contextPayload.withJSONCString({ cStr -> String? in
            guard let out = contextMenuItemsJSONFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil else { return [] }
        return decodeABIJSON([PurahABIMenuItem].self, from: json, source: "contextMenuItems") ?? []
    }

    public func contextMenuActions(subItemId: String?, context: PurahPluginContext) -> [PurahMenuAction] {
        hostBridge.registerStore(context.store, for: manifest.id)
        guard contextMenuItemsJSONFn != nil else { return [] }
        let payload = PurahABIContextPayload.from(context: context, subItemId: subItemId)
        let menuItems = contextMenuItems(contextPayload: payload)
        return menuItems.compactMap { item in
            guard item.isSeparator != true, !item.id.isEmpty, !item.title.isEmpty else {
                return nil
            }
            return PurahMenuAction(
                id: item.id,
                title: item.title,
                systemImage: item.systemImage,
                isDestructive: item.isDestructive ?? false,
                action: { [weak self] in
                    self?.invokeContextMenuAction(actionId: item.id, subItemId: subItemId, context: context)
                }
            )
        }
    }

    public func invokeContextMenuAction(
        actionId: String,
        subItemId: String? = nil,
        context: PurahPluginContext
    ) {
        hostBridge.registerStore(context.store, for: manifest.id)
        guard let onContextMenuActionFn else { return }
        let payload = PurahABIContextPayload.from(context: context, subItemId: subItemId)
        payload.withJSONCString { ctxPtr in
            actionId.withCString { actionPtr in
                onContextMenuActionFn(ctxPtr, actionPtr)
            }
        }
        bumpRenderRevision()
    }

    public func invokeContextMenuAction(
        actionId: String,
        store: PurahWorkspaceStore
    ) {
        hostBridge.registerStore(store, for: manifest.id)
        guard let onContextMenuActionFn else { return }
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        payload.withJSONCString { ctxPtr in
            actionId.withCString { actionPtr in
                onContextMenuActionFn(ctxPtr, actionPtr)
            }
        }
        bumpRenderRevision()
    }

    // MARK: - Cross-Pod Handoff

    public var handoffTargets: [PurahHandoffTarget] {
        // Prefer the load-time snapshot so SwiftUI body passes (`supportedDropTypes`,
        // right-click menus) stay O(1) without calling across the C-ABI boundary per frame.
        if let declaredHandoffTargets {
            return declaredHandoffTargets
        }
        if let handoffTargetsFn {
            let payload = PurahABIContextPayload.forLoadTime(pluginId: manifest.id)
            if let json = payload.withJSONCString({ cStr -> String? in
                guard let out = handoffTargetsFn(cStr) else { return nil }
                return autoreleasepool { String(cString: out) }
            }) ?? nil,
               let decoded = decodeABIJSON([PurahHandoffTarget].self, from: json, source: "handoffTargets") {
                return decoded
            }
        }
        return manifest.handoffTargets ?? []
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        guard let receiveHandoffFn else { return false }
        hostBridge.registerStore(context.store, for: manifest.id)
        let ctxPayload = PurahABIContextPayload.from(context: context)
        guard let payloadData = try? PurahABIJSON.encoder.encode(payload),
              let payloadJSON = String(data: payloadData, encoding: .utf8) else {
            return false
        }
        return ctxPayload.withJSONCString { ctxPtr -> Bool in
            targetId.withCString { targetPtr in
                payloadJSON.withCString { bodyPtr in
                    receiveHandoffFn(ctxPtr, targetPtr, bodyPtr) != 0
                }
            }
        } ?? false
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        guard let getAIContextFn else { return nil }
        hostBridge.registerStore(store, for: manifest.id)
        let payload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        guard let json = payload.withJSONCString({ cStr -> String? in
            guard let out = getAIContextFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil,
              let decoded = decodeABIJSON(PurahAIContextContribution.self, from: json, source: "aiContext") else {
            return nil
        }
        let normalized = decoded.normalized(podId: manifest.id, displayTitle: manifest.displayName)
        return normalized.isEmpty ? nil : normalized
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        guard let getAIActionsFn else { return [] }
        let payload = PurahABIContextPayload.forLoadTime(pluginId: manifest.id)
        guard let json = payload.withJSONCString({ cStr -> String? in
            guard let out = getAIActionsFn(cStr) else { return nil }
            return autoreleasepool { String(cString: out) }
        }) ?? nil,
              let decoded = decodeABIJSON([PurahAIActionDescriptor].self, from: json, source: "aiActions") else {
            return []
        }
        return decoded.map { $0.normalized(podId: manifest.id) }
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        guard let executeAIActionFn else {
            return .failure("Action '\(actionId)' is not supported by pod '\(manifest.id)'.")
        }
        hostBridge.registerStore(store, for: manifest.id)
        let ctxPayload = PurahABIContextPayload.from(store: store, pluginId: manifest.id)
        let paramsJSON: String
        if let data = try? PurahABIJSON.sortedEncoder.encode(parameters),
           let encoded = String(data: data, encoding: .utf8) {
            paramsJSON = encoded
        } else {
            paramsJSON = "{}"
        }
        let rawResult: String? = ctxPayload.withJSONCString { ctxPtr -> String? in
            actionId.withCString { actionPtr in
                paramsJSON.withCString { paramsPtr in
                    guard let out = executeAIActionFn(ctxPtr, actionPtr, paramsPtr) else { return nil }
                    return autoreleasepool { String(cString: out) }
                }
            }
        } ?? nil

        guard let rawResult, !rawResult.isEmpty else {
            return .failure("Plugin '\(manifest.displayName)' returned no result for action '\(actionId)'.")
        }
        let result: PurahAIActionExecutionResult
        let trimmedRaw = rawResult.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedRaw.hasPrefix("{"), let data = trimmedRaw.data(using: .utf8) {
            do {
                result = try PurahABIJSON.decoder.decode(PurahAIActionExecutionResult.self, from: data)
            } catch {
                recordDiagnostic(
                    level: .warning,
                    source: "executeAIAction",
                    message: "Failed to decode PurahAIActionExecutionResult JSON for '\(actionId)': \(error.localizedDescription)"
                )
                result = .success(rawResult)
            }
        } else {
            result = .success(rawResult)
        }
        if result.succeeded {
            bumpRenderRevision()
            store.invalidateLayoutCache()
        }
        return result
    }
}

