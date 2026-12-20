// Sources/PurahCore/IntentEngine/VelocityTracker.swift
import Foundation
import CoreGraphics

public struct VelocityTracker: Sendable {
    private struct Sample: Sendable {
        let point: CGPoint
        let timestamp: Date
    }

    private var samples: [Sample] = []
    private let maxWindow: TimeInterval = 0.10 // 100ms sample window

    public init() {}

    public mutating func add(point: CGPoint, timestamp: Date = Date()) {
        // Guard against out-of-order timestamps so dt can never turn negative.
        if let last = samples.last {
            let delta = timestamp.timeIntervalSince(last.timestamp)
            if delta < 0 {
                samples = [Sample(point: point, timestamp: timestamp)]
                return
            }
            // Prevent duplicate events within sub-millisecond window from collapsing dt
            if delta < 0.003 {
                samples[samples.count - 1] = Sample(point: point, timestamp: timestamp)
                return
            }
        }

        samples.append(Sample(point: point, timestamp: timestamp))
        let cutoff = timestamp.addingTimeInterval(-maxWindow)
        samples.removeAll { $0.timestamp < cutoff }
    }

    public func currentVelocity() -> CGPoint {
        guard samples.count >= 2,
              let last = samples.last else {
            return .zero
        }
        // Pick the most recent sample separated by at least 12ms so velocity
        // tracks the trailing gesture cleanly without 100ms ghost-velocity lag
        // when the user brakes sharply on top of a pod.
        guard let anchor = samples.last(where: { last.timestamp.timeIntervalSince($0.timestamp) >= 0.012 }) ?? samples.first else {
            return .zero
        }
        let dt = last.timestamp.timeIntervalSince(anchor.timestamp)
        guard dt > 0.003 else { return .zero }
        let dx = last.point.x - anchor.point.x
        let dy = last.point.y - anchor.point.y
        return CGPoint(x: dx / dt, y: dy / dt)
    }

    public mutating func reset() {
        samples.removeAll()
    }
}
