import Foundation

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

    public enum ThermalWatchdogAction: Sendable, Equatable {
        case keepCurrentMode
        case tripThermalFuse(temperatureCelsius: Double)
        case failSafeRevertUnreadableSensors
    }

    public struct CHWAModeResolution: Sendable, Equatable {
        /// Byte value to write to `CHWA` (`0x01` = fixed 80% limit enabled, `0x00` = 100% system default).
        /// `nil` means `CHWA` should not be written (e.g., unsupported force-discharge request).
        public let chwaByte: UInt8?
        /// Honest charge mode enforced by hardware after applying this request.
        public let enforcedMode: SMCChargeControlMode?
        /// Honest hardware limit percentage (`80` or `100`), or `nil` when unchanged.
        public let enforcedLimitPercent: Int?
        /// Non-nil diagnostic message when the requested mode could not be satisfied verbatim.
        public let note: String?

        public init(
            chwaByte: UInt8?,
            enforcedMode: SMCChargeControlMode?,
            enforcedLimitPercent: Int?,
            note: String?
        ) {
            self.chwaByte = chwaByte
            self.enforcedMode = enforcedMode
            self.enforcedLimitPercent = enforcedLimitPercent
            self.note = note
        }
    }

    public static func isKeyWritable(attributes: UInt8) -> Bool {
        (attributes & SMCHelperConstants.smcWriteAttributeMask) != 0
    }

    public static func decodeChargeLimitPercent(key: String, bytes: [UInt8]) -> Int? {
        switch key {
        case "CHLT", "CHLS", "BMSC", "BCLM":
            guard let first = bytes.first, (20...100).contains(Int(first)) else { return nil }
            return Int(first)
        case "B0UC":
            guard bytes.count == 2 else { return nil }
            let le = Int(UInt16(bytes[0]) | (UInt16(bytes[1]) << 8))
            guard (20...100).contains(le) else { return nil }
            return le
        case "CHWA":
            guard let first = bytes.first else { return nil }
            if first == 1 { return SMCHelperConstants.chwaFixedLimitPercent }
            if first == 0 { return 100 }
            return nil
        default:
            return nil
        }
    }

    public static func shouldTripThermalFuse(hottestTemperatureCelsius: Double?) -> Bool {
        guard let temp = hottestTemperatureCelsius, temp.isFinite else { return false }
        return temp >= SMCHelperConstants.thermalFuseThresholdCelsius
    }

    /// Evaluates the thermal watchdog while fans are under helper control.
    /// When `fanMode != .auto` and thermal sensors cannot be read (`nil` or non-finite),
    /// fails safe by reverting fans to `.auto` rather than bypassing the 92 °C fuse.
    public static func evaluateThermalWatchdog(
        fanMode: SMCFanControlMode,
        hottestTemperatureCelsius: Double?
    ) -> ThermalWatchdogAction {
        guard fanMode != .auto else {
            return .keepCurrentMode
        }
        guard let temp = hottestTemperatureCelsius, temp.isFinite else {
            return .failSafeRevertUnreadableSensors
        }
        if temp >= SMCHelperConstants.thermalFuseThresholdCelsius {
            return .tripThermalFuse(temperatureCelsius: temp)
        }
        return .keepCurrentMode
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

    public static func resolveCHWAOnlyMode(
        requested: SMCChargeControlMode
    ) -> CHWAModeResolution {
        switch requested {
        case .systemDefault:
            return CHWAModeResolution(
                chwaByte: 0x00,
                enforcedMode: .systemDefault,
                enforcedLimitPercent: 100,
                note: nil
            )
        case .chargeLimit(let rawPercent):
            let bounded = min(
                max(rawPercent, SMCChargeControlMode.chargeLimitRange.lowerBound),
                SMCChargeControlMode.chargeLimitRange.upperBound
            )
            if bounded <= SMCHelperConstants.chwaFixedLimitPercent {
                let note: String? = bounded == SMCHelperConstants.chwaFixedLimitPercent
                    ? nil
                    : "This Mac supports fixed 80% hardware charge limiting only (CHWA); enforced 80% instead of \(bounded)%."
                return CHWAModeResolution(
                    chwaByte: 0x01,
                    enforcedMode: .chargeLimit(percent: SMCHelperConstants.chwaFixedLimitPercent),
                    enforcedLimitPercent: SMCHelperConstants.chwaFixedLimitPercent,
                    note: note
                )
            } else {
                return CHWAModeResolution(
                    chwaByte: 0x00,
                    enforcedMode: .systemDefault,
                    enforcedLimitPercent: 100,
                    note: "This Mac supports fixed 80% hardware charge limiting only (CHWA); \(bounded)% is unsupported, restored 100% default."
                )
            }
        case .forceDischarge:
            return CHWAModeResolution(
                chwaByte: nil,
                enforcedMode: nil,
                enforcedLimitPercent: nil,
                note: "Force discharge is not supported on CHWA-only hardware (80% charge limit only)."
            )
        }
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
