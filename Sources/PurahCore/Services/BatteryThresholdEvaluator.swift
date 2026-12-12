// Sources/PurahCore/Services/BatteryThresholdEvaluator.swift
import Foundation

/// Persisted battery charge-bound alert configuration.
public struct BatteryChargeAlertConfig: Codable, Sendable, Equatable {
    public var isUpperEnabled: Bool
    public var upperPercent: Int
    public var isLowerEnabled: Bool
    public var lowerPercent: Int

    public static let upperPresets: [Int] = [75, 80, 85, 90]
    public static let lowerPresets: [Int] = [15, 20, 25]

    public init(
        isUpperEnabled: Bool = false,
        upperPercent: Int = 80,
        isLowerEnabled: Bool = false,
        lowerPercent: Int = 20
    ) {
        self.isUpperEnabled = isUpperEnabled
        self.upperPercent = min(max(upperPercent, 50), 100)
        self.isLowerEnabled = isLowerEnabled
        self.lowerPercent = min(max(lowerPercent, 5), 50)
    }
}

public enum BatteryChargeBreach: Sendable, Equatable {
    case upperReached(Int)
    case lowerReached(Int)
}

/// Pure boundary-free evaluator for battery upper/lower charge notifications.
public enum BatteryThresholdEvaluator: Sendable {
    public static func breach(
        level: Int,
        isCharging: Bool,
        hasBattery: Bool,
        config: BatteryChargeAlertConfig
    ) -> BatteryChargeBreach? {
        guard hasBattery else { return nil }
        let clampedLevel = min(max(level, 0), 100)
        if config.isUpperEnabled && isCharging && clampedLevel >= config.upperPercent {
            return .upperReached(clampedLevel)
        }
        if config.isLowerEnabled && !isCharging && clampedLevel <= config.lowerPercent {
            return .lowerReached(clampedLevel)
        }
        return nil
    }
}
