// Sources/PurahCore/Services/TailFollowScrollState.swift
import Foundation
import CoreGraphics

/// Platform-agnostic scroll interaction phase bridged from SwiftUI's
/// `ScrollPhase` on macOS 15+.
public enum TailScrollPhase: Sendable, Equatable {
    case idle
    case interacting
    case decelerating
    case animating
}

/// Platform-agnostic snapshot of scroll viewport and content geometry bridged
/// from SwiftUI's `ScrollGeometry` on macOS 15+.
public struct TailScrollGeometry: Sendable, Equatable {
    public let offsetY: CGFloat
    public let contentHeight: CGFloat
    public let viewportHeight: CGFloat

    public static let zero = TailScrollGeometry(offsetY: 0, contentHeight: 0, viewportHeight: 0)

    public init(offsetY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) {
        self.offsetY = offsetY
        self.contentHeight = contentHeight
        self.viewportHeight = viewportHeight
    }

    public var distanceFromBottom: CGFloat {
        max(0, contentHeight - (offsetY + viewportHeight))
    }

    public var hasScrollableOverflow: Bool {
        contentHeight > viewportHeight + 4
    }
}

/// Deterministic state machine governing tail-following auto-scroll and the
/// floating jump-to-bottom button across streaming AI and markdown surfaces.
///
/// Key invariants:
/// - Scrolling upward while scrollable overflow exists immediately disengages
///   tail-follow (`followsTail = false`) without waiting for the viewport to
///   drift past an arbitrary threshold (avoiding the snap-back Catch-22).
/// - Geometry updates never invoke `scrollTo` and never re-pin `followsTail`
///   unless the user explicitly scrolled downward past the upward-scroll
///   cooldown and reached the bottom threshold.
public struct TailFollowScrollState: Sendable, Equatable {
    private enum ScrollDirection: Sendable, Equatable {
        case none
        case up
        case down
    }

    public static let upwardDeltaThreshold: CGFloat = 0.05
    public static let downwardDeltaThreshold: CGFloat = -0.05
    public static let upwardCooldownSeconds: TimeInterval = 0.45
    public static let nativeUpwardCooldownSeconds: TimeInterval = 0.35
    public static let showButtonDistanceThreshold: CGFloat = 18.0
    public static let activeShowButtonDistanceThreshold: CGFloat = 8.0
    public static let interactingDisengageDistanceThreshold: CGFloat = 24.0
    public static let reattachBottomThreshold: CGFloat = 32.0

    public private(set) var followsTail: Bool
    public private(set) var showsJumpToBottom: Bool = false
    public private(set) var distanceFromBottom: CGFloat = 0
    public private(set) var hasScrollableOverflow: Bool = false

    private var lastUpwardScrollAt: TimeInterval = -.infinity
    private var lastUserScrollDirection: ScrollDirection = .none

    public init(followsTail: Bool = true) {
        self.followsTail = followsTail
    }

    /// True when incoming streaming tokens or content updates should scroll to
    /// the bottom anchor.
    public var shouldAutoScrollOnContentUpdate: Bool {
        followsTail
    }

    /// Transitions state when SwiftUI reports a native `ScrollPhase` change.
    public mutating func handlePhaseChange(
        from oldPhase: TailScrollPhase,
        to newPhase: TailScrollPhase,
        now: TimeInterval
    ) {
        if newPhase == .interacting
            && followsTail
            && hasScrollableOverflow
            && distanceFromBottom > Self.interactingDisengageDistanceThreshold {
            followsTail = false
            lastUpwardScrollAt = now
            lastUserScrollDirection = .up
            showsJumpToBottom = true
        } else if (oldPhase == .interacting || oldPhase == .decelerating)
            && newPhase == .idle
            && !followsTail
            && distanceFromBottom <= Self.reattachBottomThreshold
            && lastUserScrollDirection != .up
            && (now - lastUpwardScrollAt) > Self.upwardCooldownSeconds {
            followsTail = true
            showsJumpToBottom = false
        }
    }

    /// Transitions state from native macOS 15 `onScrollGeometryChange` deltas
    /// paired with the current `TailScrollPhase`. Never invokes `scrollTo`.
    public mutating func handleGeometryChange(
        from old: TailScrollGeometry,
        to new: TailScrollGeometry,
        phase: TailScrollPhase,
        now: TimeInterval
    ) {
        guard new.viewportHeight > 0 else { return }

        distanceFromBottom = new.distanceFromBottom
        hasScrollableOverflow = new.hasScrollableOverflow

        let hasPreviousGeometry = old.viewportHeight > 0 && old.contentHeight > 0
        let deltaOffsetY = hasPreviousGeometry ? (new.offsetY - old.offsetY) : 0
        let geometryUnchanged = hasPreviousGeometry
            && abs(new.contentHeight - old.contentHeight) < 0.5
            && abs(new.viewportHeight - old.viewportHeight) < 0.5
        let isUserDriving = (phase == .interacting || phase == .decelerating)
            || (phase == .idle && geometryUnchanged && abs(deltaOffsetY) > 0.5)
        let wasOverscrolledPastBottom = hasPreviousGeometry
            && (old.offsetY + old.viewportHeight) > (old.contentHeight + 1.0)

        var didDisengageUpward = false

        // Immediate upward disengage when user scrolls toward older content,
        // ignoring MacBook trackpad rubber-band rebound snapping back from bottom overscroll.
        if isUserDriving
            && deltaOffsetY < -0.5
            && !wasOverscrolledPastBottom
            && new.distanceFromBottom > 12.0
            && new.hasScrollableOverflow {
            followsTail = false
            lastUpwardScrollAt = now
            lastUserScrollDirection = .up
            showsJumpToBottom = new.distanceFromBottom > Self.activeShowButtonDistanceThreshold
            didDisengageUpward = true
        } else if phase == .interacting
            && deltaOffsetY <= 0.5
            && new.distanceFromBottom > Self.interactingDisengageDistanceThreshold
            && new.hasScrollableOverflow {
            followsTail = false
            lastUpwardScrollAt = now
            lastUserScrollDirection = .up
            showsJumpToBottom = true
            didDisengageUpward = true
        }

        // Track deliberate downward user scroll direction.
        if isUserDriving && deltaOffsetY > 0.5 {
            lastUserScrollDirection = .down
        }

        if !followsTail {
            if !didDisengageUpward
                && new.distanceFromBottom <= Self.reattachBottomThreshold
                && lastUserScrollDirection == .down
                && (now - lastUpwardScrollAt) > Self.upwardCooldownSeconds {
                followsTail = true
                showsJumpToBottom = false
            } else if !didDisengageUpward {
                let threshold = showsJumpToBottom
                    ? Self.activeShowButtonDistanceThreshold
                    : Self.showButtonDistanceThreshold
                showsJumpToBottom = new.hasScrollableOverflow && new.distanceFromBottom > threshold
            }
        } else {
            showsJumpToBottom = false
        }
    }

    /// Processes a macOS scroll-wheel / trackpad event in AppKit coordinates
    /// (`deltaY > 0` scrolls upward toward earlier content; `deltaY < 0`
    /// scrolls downward toward the bottom).
    ///
    /// - Returns: `true` if this event disengaged tail-following.
    @discardableResult
    public mutating func handleScrollWheel(
        deltaY: CGFloat,
        deltaX: CGFloat,
        now: TimeInterval
    ) -> Bool {
        guard abs(deltaY) > abs(deltaX) else { return false }

        if deltaY > Self.upwardDeltaThreshold {
            lastUserScrollDirection = .up
            lastUpwardScrollAt = now
            if hasScrollableOverflow || distanceFromBottom > 1.0 {
                followsTail = false
                showsJumpToBottom = true
                return true
            }
        } else if deltaY < Self.downwardDeltaThreshold {
            lastUserScrollDirection = .down
            if !followsTail
                && distanceFromBottom <= Self.reattachBottomThreshold
                && (now - lastUpwardScrollAt) > Self.upwardCooldownSeconds {
                followsTail = true
                showsJumpToBottom = false
            }
        }

        return false
    }

    /// Updates viewport / content geometry from SwiftUI layout preferences.
    /// Never triggers programmatic scrolling.
    public mutating func updateGeometry(
        bottomMaxY: CGFloat,
        viewportHeight: CGFloat,
        contentHeight: CGFloat? = nil,
        now: TimeInterval
    ) {
        guard viewportHeight > 0 && bottomMaxY > 0 else { return }

        distanceFromBottom = max(0, bottomMaxY - viewportHeight)
        hasScrollableOverflow = (contentHeight ?? bottomMaxY) > viewportHeight + 4
            || distanceFromBottom > 4

        if !followsTail {
            if distanceFromBottom > Self.showButtonDistanceThreshold {
                showsJumpToBottom = true
            } else if distanceFromBottom <= Self.reattachBottomThreshold
                && lastUserScrollDirection == .down
                && (now - lastUpwardScrollAt) > Self.upwardCooldownSeconds {
                followsTail = true
                showsJumpToBottom = false
            } else if !hasScrollableOverflow {
                showsJumpToBottom = false
            }
        } else {
            showsJumpToBottom = false
        }
    }

    /// Re-engages tail-following (e.g. when tapping the jump-to-bottom button
    /// or submitting a new message).
    public mutating func jumpToBottom() {
        followsTail = true
        showsJumpToBottom = false
        lastUserScrollDirection = .none
    }

    /// Disengages tail-following when programmatically jumping to an earlier
    /// message or search match.
    public mutating func disengageForManualNavigation() {
        followsTail = false
        lastUserScrollDirection = .up
    }

    /// Converts an AppKit bottom-left window point into SwiftUI's top-left
    /// `.global` coordinate space and checks whether it lies inside `swiftUIGlobalRect`.
    public static func isEventLocationInSwiftUIGlobalRect(
        appKitLocationInWindow: CGPoint,
        windowHeight: CGFloat,
        swiftUIGlobalRect: CGRect
    ) -> Bool {
        guard windowHeight > 0, !swiftUIGlobalRect.isEmpty else { return false }
        let swiftUIPoint = CGPoint(
            x: appKitLocationInWindow.x,
            y: windowHeight - appKitLocationInWindow.y
        )
        return swiftUIGlobalRect.contains(swiftUIPoint)
    }
}
