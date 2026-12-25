// Sources/PurahUI/Common/PurahTailFollowScroll.swift
import Foundation
import Observation
import SwiftUI
import PurahCore

/// Non-re-rendering reference controller for tail-following scroll views.
///
/// Tracks scroll phase and geometry mutations internally via `@ObservationIgnored`
/// storage and publishes only a single observable UI flag (`showsJumpToBottom`),
/// mutating it exclusively when its boolean value changes. This guarantees zero
/// SwiftUI body re-renders while the user scrolls or while streaming tokens arrive.
@Observable
@MainActor
public final class TailFollowScrollController {
    @ObservationIgnored private var state: TailFollowScrollState
    @ObservationIgnored private var currentPhase: TailScrollPhase = .idle
    @ObservationIgnored private var isProgrammaticScrollInFlight: Bool = false
    @ObservationIgnored private var programmaticScrollToken: UInt64 = 0
    @ObservationIgnored private var streamingScrollTask: Task<Void, Never>?
    @ObservationIgnored private var lastStreamingScrollAt: TimeInterval = 0
    @ObservationIgnored private var pendingStreamingScrollAction: (@MainActor () -> Void)?

    /// Optional callback invoked when `followsTail` flips `false -> true`
    /// because the user scrolled back down to the bottom threshold.
    @ObservationIgnored public var onReattachedToTail: (() -> Void)?

    /// The sole observable UI property, updated only on actual state flips.
    public private(set) var showsJumpToBottom: Bool = false

    public init(followsTail: Bool = true) {
        self.state = TailFollowScrollState(followsTail: followsTail)
    }

    public var followsTail: Bool {
        state.followsTail
    }

    /// True only when tail-follow is engaged AND the user is not actively
    /// interacting or decelerating the scroll view.
    public var shouldAutoScrollOnContentUpdate: Bool {
        state.shouldAutoScrollOnContentUpdate
            && currentPhase != .interacting
            && currentPhase != .decelerating
    }

    /// Synchronizes `showsJumpToBottom` with the underlying state machine,
    /// avoiding redundant observation writes when unchanged.
    public func syncPublishedFlags() {
        let next = state.showsJumpToBottom
        guard showsJumpToBottom != next else { return }
        withAnimation(PurahMotionPolicy.surfaceSoft) {
            showsJumpToBottom = next
        }
    }

    public func handlePhaseChange(
        _ phase: TailScrollPhase,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let oldPhase = currentPhase
        let wasFollowingTail = state.followsTail
        currentPhase = phase
        if phase == .interacting {
            // An active user scroll gesture always takes immediate precedence
            // over any in-flight programmatic scrollTo.
            isProgrammaticScrollInFlight = false
            cancelPendingStreamingTailScroll()
        } else if phase == .decelerating {
            cancelPendingStreamingTailScroll()
        }
        state.handlePhaseChange(from: oldPhase, to: phase, now: now)
        syncPublishedFlags()
        if !wasFollowingTail && state.followsTail {
            onReattachedToTail?()
        }
    }

    public func handleGeometryChange(
        old: TailScrollGeometry,
        new: TailScrollGeometry,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        // Never ignore an active `.interacting` gesture. Only suppress spurious
        // offset deltas caused by our own programmatic scrollTo calls.
        if isProgrammaticScrollInFlight && currentPhase != .interacting {
            state.handleGeometryChange(from: new, to: new, phase: .animating, now: now)
            syncPublishedFlags()
            return
        }
        let wasFollowingTail = state.followsTail
        state.handleGeometryChange(from: old, to: new, phase: currentPhase, now: now)
        syncPublishedFlags()
        if !wasFollowingTail && state.followsTail {
            onReattachedToTail?()
        }
    }

    /// Cancels any pending coalesced streaming tail-scroll task.
    public func cancelPendingStreamingTailScroll() {
        streamingScrollTask?.cancel()
        streamingScrollTask = nil
        pendingStreamingScrollAction = nil
    }

    /// Coalesces rapid streaming token updates to at most ~12Hz (~80ms throttle)
    /// without firing synchronous per-token `scrollTo` bursts, and strictly skips
    /// scrolling whenever `shouldAutoScrollOnContentUpdate` is false.
    public func scheduleStreamingTailScroll(
        throttleInterval: TimeInterval = 0.08,
        action: @escaping @MainActor () -> Void
    ) {
        guard shouldAutoScrollOnContentUpdate else {
            cancelPendingStreamingTailScroll()
            return
        }
        pendingStreamingScrollAction = action
        guard streamingScrollTask == nil else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastStreamingScrollAt
        let delaySeconds = max(0.0, throttleInterval - elapsed)

        streamingScrollTask = Task { @MainActor [weak self] in
            if delaySeconds > 0.001 {
                try? await Task.sleep(for: .seconds(delaySeconds))
            } else {
                await Task.yield()
            }
            guard let self, !Task.isCancelled else { return }
            self.streamingScrollTask = nil
            let scrollAction = self.pendingStreamingScrollAction
            self.pendingStreamingScrollAction = nil
            guard self.shouldAutoScrollOnContentUpdate, let scrollAction else { return }
            self.lastStreamingScrollAt = ProcessInfo.processInfo.systemUptime
            self.performProgrammaticScrollToBottom(animated: false, action: scrollAction)
        }
    }

    /// Convenience helper scheduling a coalesced streaming scroll to a bottom anchor.
    public func scheduleStreamingTailScroll(
        using proxy: ScrollViewProxy,
        targetId: String = "assistantTimelineBottomAnchor",
        throttleInterval: TimeInterval = 0.08
    ) {
        scheduleStreamingTailScroll(throttleInterval: throttleInterval) {
            proxy.scrollTo(targetId, anchor: .bottom)
        }
    }

    /// Executes a programmatic `ScrollViewProxy.scrollTo(...)` call while marking
    /// the geometry transition as programmatic until the next main runloop tick.
    public func performProgrammaticScrollToBottom(
        animated: Bool = false,
        action: () -> Void
    ) {
        programmaticScrollToken &+= 1
        let token = programmaticScrollToken
        isProgrammaticScrollInFlight = true
        if animated {
            withAnimation(PurahMotionPolicy.surfaceSoft) {
                action()
            }
        } else {
            action()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.programmaticScrollToken == token else { return }
            self.isProgrammaticScrollInFlight = false
        }
    }

    /// Re-engages tail-following without invoking a scroll proxy action
    /// (e.g. when submitting a prompt from an external dock).
    public func jumpToBottom() {
        state.jumpToBottom()
        syncPublishedFlags()
    }

    /// Re-engages tail-following and animates to the bottom anchor when the user
    /// clicks the floating jump-to-bottom button or sends a new message.
    public func jumpToBottom(action: () -> Void) {
        cancelPendingStreamingTailScroll()
        state.jumpToBottom()
        syncPublishedFlags()
        performProgrammaticScrollToBottom(animated: true, action: action)
    }

    /// Disengages tail-following when programmatically jumping to an earlier
    /// message or search match.
    public func disengageForManualNavigation() {
        cancelPendingStreamingTailScroll()
        state.disengageForManualNavigation()
        syncPublishedFlags()
    }
}

public extension View {
    /// Attaches native macOS 15+ scroll geometry and scroll phase tracking to a
    /// `ScrollView` / `PurahScrollableBody` without `NSViewRepresentable`,
    /// `PreferenceKey`, hover overlays, or `NSEvent` monitors.
    func purahTailFollow(
        controller: TailFollowScrollController,
        isEnabled: Bool = true
    ) -> some View {
        modifier(PurahTailFollowModifier(controller: controller, isEnabled: isEnabled))
    }
}

private struct PurahTailFollowModifier: ViewModifier {
    let controller: TailFollowScrollController
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            if #available(macOS 15.0, *) {
                content
                    .onScrollPhaseChange { _, newPhase in
                        controller.handlePhaseChange(Self.mapPhase(newPhase))
                    }
                    .onScrollGeometryChange(for: TailScrollGeometry.self) { geo in
                        TailScrollGeometry(
                            offsetY: geo.contentOffset.y + geo.contentInsets.top,
                            contentHeight: geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom,
                            viewportHeight: geo.containerSize.height
                        )
                    } action: { oldGeo, newGeo in
                        controller.handleGeometryChange(old: oldGeo, new: newGeo)
                    }
            } else {
                content
            }
        } else {
            content
        }
    }

    @available(macOS 15.0, *)
    private static func mapPhase(_ phase: ScrollPhase) -> TailScrollPhase {
        switch phase {
        case .idle:
            return .idle
        case .tracking, .interacting:
            return .interacting
        case .decelerating:
            return .decelerating
        case .animating:
            return .animating
        @unknown default:
            return .idle
        }
    }
}
