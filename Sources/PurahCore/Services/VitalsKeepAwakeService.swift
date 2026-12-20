import Foundation
import Observation
import os
import IOKit.pwr_mgt

public enum VitalsKeepAwakePreset: Sendable, Equatable {
    case off
    case minutes(Int)
    case indefinite
}

public enum VitalsKeepAwakeMode: Codable, Sendable, Equatable {
    case off
    case indefinite
    case timed(minutes: Int, expiresAt: Date)

    public var isActive: Bool {
        self != .off
    }
}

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
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let assertionLock = OSAllocatedUnfairLock<UInt32?>(initialState: nil)
    @ObservationIgnored private let expiryTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    @ObservationIgnored private var expiryGeneration: UInt64 = 0

    public init(
        driver: AssertionDriver = .live,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.driver = driver
        self.nowProvider = now
        self.sleep = sleep
    }

    deinit {
        let pendingTask = expiryTaskLock.withLock { current -> Task<Void, Never>? in
            let task = current
            current = nil
            return task
        }
        pendingTask?.cancel()

        if let heldID = assertionLock.withLock({ state -> UInt32? in
            let current = state
            state = nil
            return current
        }) {
            driver.release(heldID)
        }
    }

    public func apply(_ preset: VitalsKeepAwakePreset) {
        switch preset {
        case .off:
            turnOff()
        case .indefinite:
            cancelExpiryTask()
            guard ensureAssertionAcquired() else {
                mode = .off
                return
            }
            mode = .indefinite
        case .minutes(let minutes):
            guard minutes > 0 else {
                turnOff()
                return
            }
            setTimed(duration: TimeInterval(minutes) * 60.0, minutes: minutes)
        }
    }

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

        expiryGeneration &+= 1
        let generation = expiryGeneration
        let sleep = self.sleep
        let task = Task { @MainActor [weak self] in
            do {
                try await sleep(.seconds(duration))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.handleExpiry(generation: generation)
        }
        expiryTaskLock.withLock { $0 = task }
    }

    public func turnOff() {
        cancelExpiryTask()
        mode = .off
        releaseAssertionIfHeld()
    }

    public func shutdown() {
        turnOff()
    }

    internal func waitForExpiryTaskForTesting() async {
        let task = expiryTaskLock.withLock { $0 }
        await task?.value
    }

    public func remainingSeconds(now: Date = Date()) -> Int? {
        guard case .timed(_, let expiresAt) = mode else { return nil }
        return max(Int(ceil(expiresAt.timeIntervalSince(now))), 0)
    }

    private func handleExpiry(generation: UInt64) {
        guard expiryGeneration == generation else { return }
        // Clear our task handle without self-cancelling the currently executing task.
        expiryTaskLock.withLock { $0 = nil }
        mode = .off
        releaseAssertionIfHeld()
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
        expiryGeneration &+= 1
        let previous = expiryTaskLock.withLock { current -> Task<Void, Never>? in
            let task = current
            current = nil
            return task
        }
        previous?.cancel()
    }
}
