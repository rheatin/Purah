// Sources/PurahCore/Services/VitalsKeepAwakeService.swift
import Foundation
import Observation
import os
import IOKit.pwr_mgt

/// Discriminated union representing the Keep Awake assertion state.
/// Making the timer metadata part of `.timed` keeps illegal states
/// (such as an expiry timestamp while `.off` or `.indefinite`) unrepresentable.
public enum VitalsKeepAwakeMode: Codable, Sendable, Equatable {
    case off
    case indefinite
    case timed(minutes: Int, expiresAt: Date)

    public var isActive: Bool {
        self != .off
    }
}

/// Manages a user-idle display-sleep prevention assertion (`IOPMAssertion`).
///
/// The OS assertion driver is injectable so unit tests verify the full state
/// machine and acquire/release balance without ever holding real macOS power
/// assertions.
@Observable
@MainActor
public final class VitalsKeepAwakeService {
    public static let shared = VitalsKeepAwakeService()

    public static let presetMinutes: [Int] = [15, 60, 180]

    public struct AssertionDriver: Sendable {
        public let acquire: @Sendable (String) -> UInt32?
        public let release: @Sendable (UInt32) -> Void

        public init(
            acquire: @escaping @Sendable (String) -> UInt32?,
            release: @escaping @Sendable (UInt32) -> Void
        ) {
            self.acquire = acquire
            self.release = release
        }

        public static let live = AssertionDriver(
            acquire: { reason in
                var assertionID: IOPMAssertionID = 0
                let result = IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    reason as CFString,
                    &assertionID
                )
                return result == kIOReturnSuccess ? assertionID : nil
            },
            release: { id in
                _ = IOPMAssertionRelease(id)
            }
        )
    }

    public private(set) var mode: VitalsKeepAwakeMode = .off

    public var isActive: Bool {
        mode.isActive
    }

    @ObservationIgnored private let driver: AssertionDriver
    @ObservationIgnored private let nowProvider: @Sendable () -> Date
    @ObservationIgnored private let assertionLock = OSAllocatedUnfairLock<UInt32?>(initialState: nil)
    @ObservationIgnored private var expiryTask: Task<Void, Never>?

    public init(
        driver: AssertionDriver = .live,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.driver = driver
        self.nowProvider = now
    }

    deinit {
        if let heldID = assertionLock.withLock({ state -> UInt32? in
            let current = state
            state = nil
            return current
        }) {
            driver.release(heldID)
        }
    }

    /// Idempotently activates Keep Awake for `minutes` (`.timed`), or
    /// indefinitely when `minutes == nil`. Reusing an already-held OS assertion
    /// prevents assertion leaks when switching presets.
    public func setPreset(minutes: Int?) {
        guard let minutes else {
            cancelExpiryTask()
            guard ensureAssertionAcquired() else {
                mode = .off
                return
            }
            mode = .indefinite
            return
        }

        guard minutes > 0 else {
            turnOff()
            return
        }

        setTimed(duration: TimeInterval(minutes) * 60.0, minutes: minutes)
    }

    /// Activates `.timed` for an explicit wall-clock `duration`. Used by
    /// `setPreset(minutes:)` and directly by deterministic expiry tests.
    public func setTimed(duration: TimeInterval, minutes: Int) {
        guard duration.isFinite, duration > 0, minutes > 0 else {
            turnOff()
            return
        }

        cancelExpiryTask()
        guard ensureAssertionAcquired() else {
            mode = .off
            return
        }

        let expiresAt = nowProvider().addingTimeInterval(duration)
        mode = .timed(minutes: minutes, expiresAt: expiresAt)

        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(duration))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.turnOff()
        }
    }

    /// Idempotently releases any held assertion, cancels pending expiry timers,
    /// and transitions to `.off`.
    public func turnOff() {
        cancelExpiryTask()
        releaseAssertionIfHeld()
        mode = .off
    }

    /// Guaranteed teardown hook invoked on app termination.
    public func shutdown() {
        turnOff()
    }

    /// Remaining whole seconds while `.timed`, or `nil` when `.off` or `.indefinite`.
    public func remainingSeconds(now: Date = Date()) -> Int? {
        guard case .timed(_, let expiresAt) = mode else { return nil }
        return max(Int(ceil(expiresAt.timeIntervalSince(now))), 0)
    }

    private func ensureAssertionAcquired() -> Bool {
        let alreadyHeld = assertionLock.withLock { $0 != nil }
        if alreadyHeld {
            return true
        }
        guard let acquiredID = driver.acquire("Purah Vitals Keep Awake") else {
            return false
        }
        assertionLock.withLock { $0 = acquiredID }
        return true
    }

    private func releaseAssertionIfHeld() {
        let heldID = assertionLock.withLock { state -> UInt32? in
            let current = state
            state = nil
            return current
        }
        if let heldID {
            driver.release(heldID)
        }
    }

    private func cancelExpiryTask() {
        expiryTask?.cancel()
        expiryTask = nil
    }
}
