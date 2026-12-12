// Sources/PurahCore/Plugins/PurahPodCapabilityProvider.swift
import Foundation

/// What a pod is doing right now.
///
/// This is a *state* a plugin reports, not a view it draws: the host owns the
/// rendering (one full-span sweep over the rail bar), so every plugin that
/// gains a long-running task gets the same visual without copying it, and the
/// host can keep the alert beacon quiet while the work is still in progress.
public enum PurahPodActivity: Sendable, Equatable {
    case idle
    /// The plugin is mid-task (streaming an answer, running a command).
    case working
}

/// Allowed horizontal extrusion range for a pod's drawer.
///
/// Plugins declare their own minimum and maximum when their content needs a
/// specific envelope (including narrow drawers below `fallbackMinimum`). The
/// host only enforces `structuralMinimum` (so the host header bar never
/// collapses) and `canvasMaximum` (strictly inside `PurahRailCanvas.maxWidth`
/// so shadow and catch-corridor margins stay intact). Base fallback bounds
/// apply only to dimensions a plugin leaves unspecified.
public struct PurahDrawerWidthBounds: Codable, Sendable, Equatable {
    public static let structuralMinimum: CGFloat = 140.0
    public static let canvasMaximum: CGFloat = 560.0
    public static let fallbackMinimum: CGFloat = 260.0
    public static let fallbackMaximum: CGFloat = 560.0

    public let minimum: CGFloat
    public let maximum: CGFloat

    public init(minimum: CGFloat, maximum: CGFloat) {
        let safeMin = minimum.isFinite ? min(max(minimum, Self.structuralMinimum), Self.canvasMaximum) : Self.fallbackMinimum
        let safeMax = maximum.isFinite ? min(max(maximum, safeMin), Self.canvasMaximum) : max(safeMin, Self.fallbackMaximum)
        self.minimum = safeMin
        self.maximum = safeMax
    }

    public func clamped(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return minimum }
        return min(max(width, minimum), maximum)
    }

    public static func resolve(
        declaredMinimum: CGFloat?,
        declaredMaximum: CGFloat?,
        defaultWidth: CGFloat
    ) -> PurahDrawerWidthBounds {
        let rawDefault = defaultWidth.isFinite ? defaultWidth : fallbackMinimum
        let safeDefault = min(max(rawDefault, structuralMinimum), canvasMaximum)

        let resolvedMinimum: CGFloat
        if let declaredMinimum, declaredMinimum.isFinite {
            resolvedMinimum = min(max(declaredMinimum, structuralMinimum), safeDefault)
        } else {
            resolvedMinimum = min(max(fallbackMinimum, safeDefault - 60.0), safeDefault)
        }

        let resolvedMaximum: CGFloat
        if let declaredMaximum, declaredMaximum.isFinite {
            resolvedMaximum = max(min(declaredMaximum, canvasMaximum), safeDefault)
        } else {
            resolvedMaximum = max(min(fallbackMaximum, safeDefault + 140.0), safeDefault)
        }

        return PurahDrawerWidthBounds(minimum: resolvedMinimum, maximum: resolvedMaximum)
    }
}

@MainActor
public protocol PurahPodCapabilityProvider: Sendable {
    var podId: String { get }
    var isDecomposed: Bool { get }
    var subItemCount: Int { get }
    var subItemTitles: [String] { get }

    func isDecomposed(store: PurahWorkspaceStore) -> Bool
    func subItemCount(store: PurahWorkspaceStore) -> Int
    func subItemId(at index: Int, store: PurahWorkspaceStore) -> String?
    func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String?

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat
    func hasPinnedChild(store: PurahWorkspaceStore) -> Bool
    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool

    /// Autonomously declared preferred drawer width.
    /// Return nil to fall back to the base layout engine's text-length estimation.
    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat?

    /// Declared allowed drawer width range for user per-pod customization.
    /// Return nil to let the host derive fallback bounds around the default width.
    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds?

    /// Width of one stepped chip's card, when it is not the composite width.
    ///
    /// The click-through hit box is built from this, so a chip that draws
    /// narrower than `adaptiveDrawerWidth` cannot claim desktop it does not
    /// cover. Return nil when the chip uses the composite width.
    func steppedDrawerWidth(store: PurahWorkspaceStore) -> CGFloat?

    /// Autonomously declared preferred drawer height when operating in Expanded drawer mode.
    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat

    /// What the pod is doing right now. The host renders `.working` as a sweep
    /// over the rail bar and suppresses the alert beacon meanwhile, so a
    /// plugin reports state instead of drawing its own progress view.
    func activity(store: PurahWorkspaceStore) -> PurahPodActivity

    /// Ergonomic policy defining chip height bounds, maximum visible items, and overflow behavior.
    var decomposedPolicy: PurahDecomposedPolicy { get }
    func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy

    func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore)
}

public extension PurahPodCapabilityProvider {
    var isDecomposed: Bool { false }
    var subItemCount: Int { 0 }
    var subItemTitles: [String] { [] }
    var decomposedPolicy: PurahDecomposedPolicy { .standardComposite }

    func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {}

    func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        isDecomposed
    }

    func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    func subItemCount(store: PurahWorkspaceStore) -> Int {
        subItemCount
    }

    func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        nil
    }

    func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        guard index >= 0, index < subItemTitles.count else { return nil }
        return subItemTitles[index]
    }

    func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 120.0 }
    func hasPinnedChild(store: PurahWorkspaceStore) -> Bool { false }
    func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool { false }
    func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { nil }
    func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? { nil }
    func steppedDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { nil }
    func activity(store: PurahWorkspaceStore) -> PurahPodActivity { .idle }

    func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        max(minimumDrawerHeight(store: store) * 1.5, 240.0)
    }
}
