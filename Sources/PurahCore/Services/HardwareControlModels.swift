import Foundation

public enum SMCChargeControlMode: Codable, Sendable, Equatable, Hashable {
    case systemDefault
    case chargeLimit(percent: Int)
    case forceDischarge(targetPercent: Int)

    public static let chargeLimitRange: ClosedRange<Int> = 60...95
    public static let forceDischargeRange: ClosedRange<Int> = 20...80

    public var clamped: SMCChargeControlMode {
        switch self {
        case .systemDefault:
            return .systemDefault
        case .chargeLimit(let percent):
            let bounded = min(max(percent, Self.chargeLimitRange.lowerBound), Self.chargeLimitRange.upperBound)
            return .chargeLimit(percent: bounded)
        case .forceDischarge(let targetPercent):
            let bounded = min(max(targetPercent, Self.forceDischargeRange.lowerBound), Self.forceDischargeRange.upperBound)
            return .forceDischarge(targetPercent: bounded)
        }
    }

    public var isCustomActive: Bool {
        self != .systemDefault
    }
}

public enum SMCFanControlMode: Codable, Sendable, Equatable, Hashable {
    case auto
    case presetSilent
    case presetCool
    case presetMax
    case manual(ratio: Double)

    public var targetRatio: Double? {
        switch self {
        case .auto:
            return nil
        case .presetSilent:
            return 0.20
        case .presetCool:
            return 0.65
        case .presetMax:
            return 1.00
        case .manual(let ratio):
            guard ratio.isFinite else { return 0.0 }
            return min(max(ratio, 0.0), 1.0)
        }
    }

    public var isManualActive: Bool {
        self != .auto
    }
}

public enum SMCHelperCommand: Codable, Sendable, Equatable {
    case ping
    case setChargeMode(SMCChargeControlMode)
    case setFanMode(SMCFanControlMode)
    case restoreAllDefaults
}

public struct SMCHelperStatus: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var chargeMode: SMCChargeControlMode
    public var fanMode: SMCFanControlMode
    public var thermalFuseTripped: Bool
    public var supportedChargeControl: Bool
    public var fanCount: Int
    public var lastError: String?
    public var activeHardwareLimitPercent: Int?

    public init(
        isConnected: Bool = false,
        chargeMode: SMCChargeControlMode = .systemDefault,
        fanMode: SMCFanControlMode = .auto,
        thermalFuseTripped: Bool = false,
        supportedChargeControl: Bool = false,
        fanCount: Int = 0,
        lastError: String? = nil,
        activeHardwareLimitPercent: Int? = nil
    ) {
        self.isConnected = isConnected
        self.chargeMode = chargeMode
        self.fanMode = fanMode
        self.thermalFuseTripped = thermalFuseTripped
        self.supportedChargeControl = supportedChargeControl
        self.fanCount = fanCount
        self.lastError = lastError
        self.activeHardwareLimitPercent = activeHardwareLimitPercent
    }
}

public enum SMCHelperConstants: Sendable {
    public static let machServiceName = "com.rheatin.purah.smc-helper"
    public static let plistName = "com.rheatin.purah.smc-helper.plist"
    public static let thermalFuseThresholdCelsius: Double = 92.0
    public static let chargeHysteresisBandPercent: Int = 3
    public static let dischargeFloorPercent: Int = 20
    public static let clientHeartbeatTimeoutSeconds: TimeInterval = 20.0
}

public enum SMCHardwareSafetyPolicy: Sendable {
    public struct ChargeControlDecision: Sendable, Equatable {
        public let inhibitCharging: Bool
        public let inhibitAdapter: Bool
        public let nextMode: SMCChargeControlMode
        public let firmwareLimitPercent: Int

        public init(
            inhibitCharging: Bool,
            inhibitAdapter: Bool,
            nextMode: SMCChargeControlMode,
            firmwareLimitPercent: Int
        ) {
            self.inhibitCharging = inhibitCharging
            self.inhibitAdapter = inhibitAdapter
            self.nextMode = nextMode
            self.firmwareLimitPercent = firmwareLimitPercent
        }
    }

    public static func shouldTripThermalFuse(hottestTemperatureCelsius: Double?) -> Bool {
        guard let temp = hottestTemperatureCelsius, temp.isFinite else { return false }
        return temp >= SMCHelperConstants.thermalFuseThresholdCelsius
    }

    public static func targetRPM(
        for mode: SMCFanControlMode,
        minRPM: Double,
        maxRPM: Double
    ) -> Double? {
        guard let ratio = mode.targetRatio else { return nil }
        guard minRPM.isFinite, maxRPM.isFinite, maxRPM >= minRPM, maxRPM > 0 else { return nil }
        let clampedMin = max(minRPM, 0)
        let target = clampedMin + (maxRPM - clampedMin) * ratio
        return min(max(target, clampedMin), maxRPM)
    }

    public static func evaluateChargeControl(
        mode: SMCChargeControlMode,
        batteryLevel: Int,
        currentlyInhibitingCharge: Bool
    ) -> ChargeControlDecision {
        let clampedLevel = min(max(batteryLevel, 0), 100)
        switch mode {
        case .systemDefault:
            return ChargeControlDecision(
                inhibitCharging: false,
                inhibitAdapter: false,
                nextMode: .systemDefault,
                firmwareLimitPercent: 100
            )
        case .chargeLimit(let rawLimit):
            let limit = min(max(rawLimit, SMCHelperConstants.dischargeFloorPercent), 95)
            let shouldInhibit: Bool
            if clampedLevel >= limit {
                shouldInhibit = true
            } else if clampedLevel <= limit - SMCHelperConstants.chargeHysteresisBandPercent {
                shouldInhibit = false
            } else {
                shouldInhibit = currentlyInhibitingCharge
            }
            return ChargeControlDecision(
                inhibitCharging: shouldInhibit,
                inhibitAdapter: false,
                nextMode: .chargeLimit(percent: limit),
                firmwareLimitPercent: limit
            )
        case .forceDischarge(let rawTarget):
            let floor = min(max(rawTarget, SMCHelperConstants.dischargeFloorPercent), 80)
            if clampedLevel <= floor {
                return ChargeControlDecision(
                    inhibitCharging: true,
                    inhibitAdapter: false,
                    nextMode: .chargeLimit(percent: floor),
                    firmwareLimitPercent: floor
                )
            }
            return ChargeControlDecision(
                inhibitCharging: true,
                inhibitAdapter: true,
                nextMode: .forceDischarge(targetPercent: floor),
                firmwareLimitPercent: floor
            )
        }
    }
}
