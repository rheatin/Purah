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

public enum SMCChargeControlCapability: String, Codable, Sendable, Equatable, Hashable {
    /// No writable charge-control SMC keys are available on this Mac.
    case unsupported
    /// Only the Apple Silicon `CHWA` boolean flag (fixed 80% on vs 100% off) is writable.
    case fixed80PercentOnly
    /// Writable percentage firmware limit (`CHLS`/`CHLT`/`B0UC`) or charge-inhibit hysteresis is available.
    case fullRange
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
    public var chargeControlCapability: SMCChargeControlCapability

    public init(
        isConnected: Bool = false,
        chargeMode: SMCChargeControlMode = .systemDefault,
        fanMode: SMCFanControlMode = .auto,
        thermalFuseTripped: Bool = false,
        supportedChargeControl: Bool = false,
        fanCount: Int = 0,
        lastError: String? = nil,
        activeHardwareLimitPercent: Int? = nil,
        chargeControlCapability: SMCChargeControlCapability? = nil
    ) {
        self.isConnected = isConnected
        self.chargeMode = chargeMode
        self.fanMode = fanMode
        self.thermalFuseTripped = thermalFuseTripped
        self.supportedChargeControl = supportedChargeControl
        self.fanCount = fanCount
        self.lastError = lastError
        self.activeHardwareLimitPercent = activeHardwareLimitPercent
        self.chargeControlCapability = chargeControlCapability
            ?? (supportedChargeControl ? .fullRange : .unsupported)
    }

    private enum CodingKeys: String, CodingKey {
        case isConnected
        case chargeMode
        case fanMode
        case thermalFuseTripped
        case supportedChargeControl
        case fanCount
        case lastError
        case activeHardwareLimitPercent
        case chargeControlCapability
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let isConnected = try container.decode(Bool.self, forKey: .isConnected)
        let chargeMode = try container.decode(SMCChargeControlMode.self, forKey: .chargeMode)
        let fanMode = try container.decode(SMCFanControlMode.self, forKey: .fanMode)
        let thermalFuseTripped = try container.decode(Bool.self, forKey: .thermalFuseTripped)
        let supportedChargeControl = try container.decode(Bool.self, forKey: .supportedChargeControl)
        let fanCount = try container.decode(Int.self, forKey: .fanCount)
        let lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        let activeHardwareLimitPercent = try container.decodeIfPresent(Int.self, forKey: .activeHardwareLimitPercent)
        let capability = try container.decodeIfPresent(
            SMCChargeControlCapability.self,
            forKey: .chargeControlCapability
        ) ?? (supportedChargeControl ? .fullRange : .unsupported)

        self.init(
            isConnected: isConnected,
            chargeMode: chargeMode,
            fanMode: fanMode,
            thermalFuseTripped: thermalFuseTripped,
            supportedChargeControl: supportedChargeControl,
            fanCount: fanCount,
            lastError: lastError,
            activeHardwareLimitPercent: activeHardwareLimitPercent,
            chargeControlCapability: capability
        )
    }
}

public enum SMCHelperConstants: Sendable {
    public static let machServiceName = "com.rheatin.purah.smc-helper"
    public static let plistName = "com.rheatin.purah.smc-helper.plist"
    public static let requiredClientIdentifier = "com.rheatin.purah"
    public static let xpcPayloadKey = "payload"
    public static let xpcErrorKey = "error"
    public static let xpcReplyTimeoutSeconds: TimeInterval = 5.0
    public static let thermalFuseThresholdCelsius: Double = 92.0
    public static let chargeHysteresisBandPercent: Int = 3
    public static let dischargeFloorPercent: Int = 20
    public static let chwaFixedLimitPercent: Int = 80
    public static let clientHeartbeatTimeoutSeconds: TimeInterval = 20.0
    public static let idleExitTimeoutSeconds: TimeInterval = 30.0
    public static let smcWriteAttributeMask: UInt8 = 0x40
}

public enum SMCHelperWireError: Error, Equatable, Sendable {
    case missingPayload
    case invalidCommandPayload
    case invalidStatusPayload
    case replyTimedOut(seconds: TimeInterval)
}

public enum SMCHelperWireCodec: Sendable {
    public static func encodeCommand(_ command: SMCHelperCommand) throws -> Data {
        try JSONEncoder().encode(command)
    }

    public static func decodeCommand(from data: Data) throws -> SMCHelperCommand {
        guard !data.isEmpty else {
            throw SMCHelperWireError.missingPayload
        }
        do {
            return try JSONDecoder().decode(SMCHelperCommand.self, from: data)
        } catch {
            throw SMCHelperWireError.invalidCommandPayload
        }
    }

    public static func encodeStatus(_ status: SMCHelperStatus) throws -> Data {
        try JSONEncoder().encode(status)
    }

    public static func decodeStatus(from data: Data) throws -> SMCHelperStatus {
        guard !data.isEmpty else {
            throw SMCHelperWireError.missingPayload
        }
        do {
            return try JSONDecoder().decode(SMCHelperStatus.self, from: data)
        } catch {
            throw SMCHelperWireError.invalidStatusPayload
        }
    }
}

public struct SMCHelperWireReply: Sendable, Equatable {
    public let status: SMCHelperStatus
    public let payloadData: Data?
    public let errorMessage: String?
    public let isMalformedRequest: Bool

    public init(
        status: SMCHelperStatus,
        payloadData: Data?,
        errorMessage: String?,
        isMalformedRequest: Bool
    ) {
        self.status = status
        self.payloadData = payloadData
        self.errorMessage = errorMessage
        self.isMalformedRequest = isMalformedRequest
    }
}
