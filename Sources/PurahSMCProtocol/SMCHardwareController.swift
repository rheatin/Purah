import Foundation

public struct SMCKeyInfo: Sendable, Equatable {
    public let type: UInt32
    public let size: UInt8
    public let attributes: UInt8

    public init(type: UInt32, size: UInt8, attributes: UInt8) {
        self.type = type
        self.size = size
        self.attributes = attributes
    }
}

public protocol SMCHardwareBackend: Sendable {
    func getKeyInfoWithAttributes(_ key: String) -> SMCKeyInfo?
    func readRaw(_ key: String, maxLength: Int) -> [UInt8]?
    func writeRaw(_ key: String, bytes: [UInt8]) -> Bool
    func readNumber(_ key: String) -> Double?
    func getKeyCount() -> UInt32?
    func getKeyAtIndex(_ index: UInt32) -> String?
    func readBatteryCurrentCapacity() -> Int?
    func now() -> Date
    func requestIdleExit()
}

public extension SMCHardwareBackend {
    func now() -> Date { Date() }
}

/// Core Apple Silicon SMC hardware control state machine shared between the
/// privileged `PurahSMCHelper` daemon and headless CI unit tests.
///
/// Exclusively accessed on the daemon's dedicated serial `daemonQueue` in production.
public final class SMCHardwareController: @unchecked Sendable {
    public struct FanSpec: Sendable, Equatable {
        public let index: Int
        public let minRPM: Double
        public let maxRPM: Double
        public let modeKey: String
        public let targetKey: String
        public let targetType: UInt32
        public let targetSize: UInt8

        public init(
            index: Int,
            minRPM: Double,
            maxRPM: Double,
            modeKey: String,
            targetKey: String,
            targetType: UInt32,
            targetSize: UInt8
        ) {
            self.index = index
            self.minRPM = minRPM
            self.maxRPM = maxRPM
            self.modeKey = modeKey
            self.targetKey = targetKey
            self.targetType = targetType
            self.targetSize = targetSize
        }
    }

    private enum ChargeInhibitKey: Sendable {
        case chte(size: UInt8)
        case ch0bc
        case ch0j(size: UInt8)

        var label: String {
            switch self {
            case .chte(let size): return "CHTE(\(size))"
            case .ch0bc: return "CH0B/CH0C"
            case .ch0j(let size): return "CH0J(\(size))"
            }
        }
    }

    private enum AdapterInhibitKey: Sendable {
        case chie(size: UInt8)
        case ch0i(size: UInt8)

        var label: String {
            switch self {
            case .chie(let size): return "CHIE(\(size))"
            case .ch0i(let size): return "CH0I(\(size))"
            }
        }
    }

    public static let fltFourCC: UInt32 = 0x666c7420
    public static let sp78FourCC: UInt32 = 0x73703738
    public static let fpe2FourCC: UInt32 = 0x66706532

    private static let fallbackAppleSiliconThermalKeys = [
        "Tp01", "Tp05", "Tp09", "Tp0A", "Tg08", "Tg0C"
    ]

    private let backend: any SMCHardwareBackend
    private let logSink: (@Sendable (String) -> Void)?

    public let fans: [FanSpec]
    public let thermalKeys: [String]
    private let firmwareLimitKey: (key: String, size: UInt8)?
    private let b0ucAvailable: Bool
    private let chwaAvailable: Bool
    private let chargeInhibitKey: ChargeInhibitKey?
    private let adapterInhibitKey: AdapterInhibitKey?

    private var chargeMode: SMCChargeControlMode = .systemDefault
    private var isPurahManagingCharge: Bool = false
    private var fanMode: SMCFanControlMode = .auto
    private var thermalFuseTripped: Bool = false
    private var currentlyInhibitingCharge: Bool = false
    private var lastError: String?
    private var lastClientContact: Date

    public var chargeControlCapability: SMCChargeControlCapability {
        if firmwareLimitKey != nil || b0ucAvailable || chargeInhibitKey != nil {
            return .fullRange
        }
        if chwaAvailable {
            return .fixed80PercentOnly
        }
        return .unsupported
    }

    public var supportedChargeControl: Bool {
        chargeControlCapability != .unsupported
    }

    public var startupSummary: String {
        let currentHWLimit = readHardwareChargeLimitPercent()
        let fanSummary = fans.map {
            "F\($0.index)(mode=\($0.modeKey),target=\($0.targetKey),min=\(Int($0.minRPM)),max=\(Int($0.maxRPM)))"
        }.joined(separator: ",")
        return "fans=\(fans.count) [\(fanSummary)], capability=\(chargeControlCapability.rawValue), firmwareLimit=\(firmwareLimitKey?.key ?? "none"), b0uc=\(b0ucAvailable), chwa=\(chwaAvailable), chargeInhibit=\(chargeInhibitKey?.label ?? "none"), adapterInhibit=\(adapterInhibitKey?.label ?? "none"), hwLimit=\(currentHWLimit.map(String.init) ?? "nil")"
    }

    public init(
        backend: any SMCHardwareBackend,
        logSink: (@Sendable (String) -> Void)? = nil
    ) {
        self.backend = backend
        self.logSink = logSink
        self.fans = Self.discoverFans(using: backend)
        self.thermalKeys = Self.discoverThermalKeys(using: backend)
        self.firmwareLimitKey = Self.probeFirmwareLimitKey(using: backend)
        self.b0ucAvailable = Self.probeKey("B0UC", allowedSizes: [2], requireWritable: true, using: backend) != nil
        self.chwaAvailable = Self.probeKey("CHWA", allowedSizes: [1], requireWritable: true, using: backend) != nil
        self.chargeInhibitKey = Self.probeChargeInhibitKey(using: backend)
        self.adapterInhibitKey = Self.probeAdapterInhibitKey(using: backend)
        self.lastClientContact = backend.now()
    }

    /// Decodes and dispatches raw XPC command bytes, guaranteeing an explicit
    /// `SMCHelperWireReply` even for missing or malformed payloads.
    public func dispatchRawPayload(_ rawData: Data?) -> SMCHelperWireReply {
        guard let rawData, !rawData.isEmpty else {
            return makeMalformedReply("Malformed XPC request: missing command payload.")
        }
        let command: SMCHelperCommand
        do {
            command = try SMCHelperWireCodec.decodeCommand(from: rawData)
        } catch {
            log("Failed to decode XPC command payload (\(rawData.count) bytes)")
            return makeMalformedReply("Malformed or unrecognized XPC command payload.")
        }
        let status = handle(command)
        let encoded = try? SMCHelperWireCodec.encodeStatus(status)
        let encodingError = encoded == nil ? "Failed to encode SMCHelperStatus reply." : nil
        return SMCHelperWireReply(
            status: status,
            payloadData: encoded,
            errorMessage: encodingError,
            isMalformedRequest: false
        )
    }

    private func makeMalformedReply(_ message: String) -> SMCHelperWireReply {
        var errorStatus = currentStatus()
        errorStatus.lastError = message
        let encoded = try? SMCHelperWireCodec.encodeStatus(errorStatus)
        return SMCHelperWireReply(
            status: errorStatus,
            payloadData: encoded,
            errorMessage: message,
            isMalformedRequest: true
        )
    }

    public func handle(_ command: SMCHelperCommand) -> SMCHelperStatus {
        lastClientContact = backend.now()
        lastError = nil
        switch command {
        case .ping:
            break
        case .setChargeMode(let mode):
            log("Handling setChargeMode: \(mode)")
            applyChargeMode(mode)
        case .setFanMode(let mode):
            log("Handling setFanMode: \(mode)")
            thermalFuseTripped = false
            applyFanMode(mode)
        case .restoreAllDefaults:
            log("Handling restoreAllDefaults")
            restoreAllDefaults()
        }
        return currentStatus()
    }

    public func currentStatus() -> SMCHelperStatus {
        let hwLimit = readHardwareChargeLimitPercent()
        let reportedChargeMode: SMCChargeControlMode
        if chargeControlCapability == .fixed80PercentOnly {
            if let hwLimit {
                reportedChargeMode = hwLimit == SMCHelperConstants.chwaFixedLimitPercent
                    ? .chargeLimit(percent: SMCHelperConstants.chwaFixedLimitPercent)
                    : .systemDefault
            } else if isPurahManagingCharge {
                reportedChargeMode = chargeMode
            } else {
                reportedChargeMode = .systemDefault
            }
        } else if isPurahManagingCharge {
            reportedChargeMode = chargeMode
        } else if let hwLimit, (20...99).contains(hwLimit) {
            reportedChargeMode = .chargeLimit(percent: hwLimit)
        } else {
            reportedChargeMode = .systemDefault
        }

        return SMCHelperStatus(
            isConnected: true,
            chargeMode: reportedChargeMode,
            fanMode: fanMode,
            thermalFuseTripped: thermalFuseTripped,
            supportedChargeControl: supportedChargeControl,
            fanCount: fans.count,
            lastError: lastError,
            activeHardwareLimitPercent: hwLimit,
            chargeControlCapability: chargeControlCapability
        )
    }

    public func runThermalAndHeartbeatWatchdog() {
        let now = backend.now()
        let idleDuration = now.timeIntervalSince(lastClientContact)
        let clientTimedOut = idleDuration > SMCHelperConstants.clientHeartbeatTimeoutSeconds
        if clientTimedOut {
            if fanMode != .auto {
                restoreFansToAuto()
            }
            if isPurahManagingCharge, case .forceDischarge = chargeMode {
                setAdapterInhibit(false)
                setChargeInhibit(false)
                writeFirmwareChargeLimit(100)
                chargeMode = .systemDefault
                currentlyInhibitingCharge = false
                isPurahManagingCharge = false
            }
            if idleDuration > SMCHelperConstants.idleExitTimeoutSeconds,
               fanMode == .auto,
               !isPurahManagingCharge {
                log("PurahSMCHelper idle with no active overrides; exiting cleanly for on-demand launchd respawn.")
                backend.requestIdleExit()
            }
            return
        }

        switch SMCHardwareSafetyPolicy.evaluateThermalWatchdog(
            fanMode: fanMode,
            hottestTemperatureCelsius: hottestTemperatureCelsius()
        ) {
        case .keepCurrentMode:
            break
        case .tripThermalFuse(let hottest):
            restoreFansToAuto()
            thermalFuseTripped = true
            lastError = String(format: "Thermal fuse tripped at %.1f °C; fans restored to Auto.", hottest)
        case .failSafeRevertUnreadableSensors:
            restoreFansToAuto()
            thermalFuseTripped = true
            lastError = "Thermal sensors unreadable; fans restored to Auto for safety."
            log("Thermal sensors unreadable while fanMode != .auto; fail-safe reverted fans to Auto.")
        }
    }

    public func runChargeHysteresisTick() {
        guard isPurahManagingCharge,
              chargeControlCapability == .fullRange,
              chargeMode != .systemDefault else { return }
        guard let batteryLevel = backend.readBatteryCurrentCapacity() else { return }
        evaluateAndApplyChargeHardware(batteryLevel: batteryLevel)
    }

    public func restoreAllDefaults() {
        restoreFansToAuto()
        if isPurahManagingCharge {
            setAdapterInhibit(false)
            setChargeInhibit(false)
            writeFirmwareChargeLimit(100)
            chargeMode = .systemDefault
            currentlyInhibitingCharge = false
            isPurahManagingCharge = false
        }
        thermalFuseTripped = false
    }

    // MARK: - Charge Control

    private func applyChargeMode(_ mode: SMCChargeControlMode) {
        if mode != .systemDefault && !supportedChargeControl {
            isPurahManagingCharge = false
            chargeMode = .systemDefault
            lastError = "Hardware battery charge-limit control is not supported on this Mac."
            log("Charge control requested (\(mode)) but hardware battery charge-limit control is not supported on this Mac")
            return
        }

        if chargeControlCapability == .fixed80PercentOnly {
            applyCHWAOnlyChargeMode(mode)
            return
        }

        switch mode {
        case .systemDefault:
            setAdapterInhibit(false)
            setChargeInhibit(false)
            writeFirmwareChargeLimit(100)
            chargeMode = .systemDefault
            currentlyInhibitingCharge = false
            isPurahManagingCharge = false
        case .chargeLimit(let percent):
            isPurahManagingCharge = true
            let bounded = min(
                max(percent, SMCChargeControlMode.chargeLimitRange.lowerBound),
                SMCChargeControlMode.chargeLimitRange.upperBound
            )
            chargeMode = .chargeLimit(percent: bounded)
            let wroteLimit: Bool
            if let level = backend.readBatteryCurrentCapacity() {
                wroteLimit = evaluateAndApplyChargeHardware(batteryLevel: level)
            } else {
                setAdapterInhibit(false)
                wroteLimit = writeFirmwareChargeLimit(bounded)
            }
            if !wroteLimit && chargeInhibitKey == nil {
                isPurahManagingCharge = false
                chargeMode = .systemDefault
                currentlyInhibitingCharge = false
            }
        case .forceDischarge(let target):
            isPurahManagingCharge = true
            let bounded = min(
                max(target, SMCChargeControlMode.forceDischargeRange.lowerBound),
                SMCChargeControlMode.forceDischargeRange.upperBound
            )
            chargeMode = .forceDischarge(targetPercent: bounded)
            if let level = backend.readBatteryCurrentCapacity() {
                evaluateAndApplyChargeHardware(batteryLevel: level)
            } else {
                setAdapterInhibit(true)
            }
        }
    }

    private func applyCHWAOnlyChargeMode(_ mode: SMCChargeControlMode) {
        let resolution = SMCHardwareSafetyPolicy.resolveCHWAOnlyMode(requested: mode)
        guard let chwaByte = resolution.chwaByte,
              let enforcedMode = resolution.enforcedMode else {
            lastError = resolution.note
            return
        }

        guard writeRaw("CHWA", bytes: [chwaByte]) else {
            isPurahManagingCharge = false
            chargeMode = .systemDefault
            currentlyInhibitingCharge = false
            lastError = "SMC rejected charge-limit write (CHWA)."
            log("SMC rejected charge-limit write (CHWA) byte=\(chwaByte)")
            return
        }

        chargeMode = enforcedMode
        isPurahManagingCharge = (enforcedMode != .systemDefault)
        currentlyInhibitingCharge = false
        lastError = resolution.note
    }

    @discardableResult
    private func evaluateAndApplyChargeHardware(batteryLevel: Int) -> Bool {
        let decision = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: chargeMode,
            batteryLevel: batteryLevel,
            currentlyInhibitingCharge: currentlyInhibitingCharge
        )

        switch chargeMode {
        case .systemDefault:
            setAdapterInhibit(false)
            setChargeInhibit(false)
            let wrote = writeFirmwareChargeLimit(100)
            currentlyInhibitingCharge = false
            return wrote
        case .chargeLimit:
            setAdapterInhibit(decision.inhibitAdapter)
            let wrote = writeFirmwareChargeLimit(decision.firmwareLimitPercent)
            if !wrote && chargeInhibitKey == nil {
                isPurahManagingCharge = false
                chargeMode = .systemDefault
                currentlyInhibitingCharge = false
                return false
            }
            if decision.inhibitCharging != currentlyInhibitingCharge {
                setChargeInhibit(decision.inhibitCharging)
                currentlyInhibitingCharge = decision.inhibitCharging
            } else if decision.inhibitCharging {
                setChargeInhibit(true)
            }
            return wrote
        case .forceDischarge:
            let wrote = writeFirmwareChargeLimit(decision.firmwareLimitPercent)
            setChargeInhibit(decision.inhibitCharging)
            setAdapterInhibit(decision.inhibitAdapter)
            currentlyInhibitingCharge = decision.inhibitCharging
            chargeMode = decision.nextMode
            return wrote
        }
    }

    @discardableResult
    private func writeFirmwareChargeLimit(_ percent: Int) -> Bool {
        let clamped = UInt8(min(max(percent, 20), 100))
        var attemptedKeys: [String] = []
        var anySucceeded = false

        if let keyInfo = firmwareLimitKey {
            let targetSize = Int(keyInfo.size)
            var bytes: [UInt8]
            if let existing = backend.readRaw(keyInfo.key, maxLength: max(targetSize, 8)),
               existing.count == targetSize {
                bytes = existing
            } else {
                bytes = [UInt8](repeating: 0, count: targetSize)
            }
            if !bytes.isEmpty {
                bytes[0] = clamped
                attemptedKeys.append(keyInfo.key)
                if writeRaw(keyInfo.key, bytes: bytes) {
                    anySucceeded = true
                }
            }
        }
        if b0ucAvailable {
            attemptedKeys.append("B0UC")
            if writeRaw("B0UC", bytes: [clamped, 0x00]) {
                anySucceeded = true
            }
        } else if firmwareLimitKey == nil && chwaAvailable {
            attemptedKeys.append("CHWA")
            if writeRaw("CHWA", bytes: [clamped <= UInt8(SMCHelperConstants.chwaFixedLimitPercent) ? 0x01 : 0x00]) {
                anySucceeded = true
            }
        }

        if !attemptedKeys.isEmpty && !anySucceeded {
            let keysList = attemptedKeys.joined(separator: ", ")
            lastError = "SMC rejected charge-limit write (\(keysList))."
            log("SMC rejected charge-limit write (\(keysList)) for \(clamped)%")
        }
        return anySucceeded
    }

    private func setChargeInhibit(_ inhibit: Bool) {
        guard let key = chargeInhibitKey else { return }
        switch key {
        case .chte(let size):
            var bytes = [UInt8](repeating: 0, count: Int(size))
            if inhibit { bytes[0] = 0x01 }
            if !writeRaw("CHTE", bytes: bytes) {
                lastError = "Failed writing CHTE."
            }
        case .ch0bc:
            let val: UInt8 = inhibit ? 0x02 : 0x00
            let okB = writeRaw("CH0B", bytes: [val])
            let okC = writeRaw("CH0C", bytes: [val])
            if !okB && !okC {
                lastError = "Failed writing CH0B/CH0C."
            }
        case .ch0j(let size):
            var bytes = [UInt8](repeating: 0, count: Int(size))
            if inhibit { bytes[0] = 0x01 }
            if !writeRaw("CH0J", bytes: bytes) {
                lastError = "Failed writing CH0J."
            }
        }
    }

    private func setAdapterInhibit(_ inhibit: Bool) {
        guard let key = adapterInhibitKey else { return }
        switch key {
        case .chie(let size):
            var bytes = [UInt8](repeating: 0, count: Int(size))
            if inhibit { bytes[0] = 0x08 }
            if !writeRaw("CHIE", bytes: bytes) {
                lastError = "Failed writing CHIE."
            }
        case .ch0i(let size):
            var bytes = [UInt8](repeating: 0, count: Int(size))
            if inhibit { bytes[0] = 0x01 }
            if !writeRaw("CH0I", bytes: bytes) {
                lastError = "Failed writing CH0I."
            }
        }
    }

    // MARK: - Fan Control

    private func applyFanMode(_ mode: SMCFanControlMode) {
        guard !fans.isEmpty else {
            fanMode = .auto
            lastError = "No controllable fans discovered."
            return
        }
        guard mode.targetRatio != nil else {
            restoreFansToAuto()
            return
        }

        let wasManual = (fanMode != .auto)
        var failedKeys: [String] = []
        var manualModeEnabledIndices: Set<Int> = []
        var rolledBackIndices: Set<Int> = []

        for fan in fans {
            guard writeRaw(fan.modeKey, bytes: [1]) else {
                failedKeys.append(fan.modeKey)
                break
            }
            manualModeEnabledIndices.insert(fan.index)

            let targetRPM = SMCHardwareSafetyPolicy.targetRPM(
                for: mode,
                minRPM: fan.minRPM,
                maxRPM: fan.maxRPM
            ) ?? fan.minRPM
            if !writeFanTargetRPM(fan: fan, rpm: targetRPM) {
                failedKeys.append(fan.targetKey)
                // Immediately roll back F<idx>Md to Auto (0) so hardware is never
                // left stuck in manual mode outside watchdog protection.
                _ = writeRaw(fan.modeKey, bytes: [0])
                rolledBackIndices.insert(fan.index)
                manualModeEnabledIndices.remove(fan.index)
                break
            }
        }

        if !failedKeys.isEmpty {
            for fan in fans where !rolledBackIndices.contains(fan.index)
                && (manualModeEnabledIndices.contains(fan.index) || wasManual) {
                _ = writeRaw(fan.modeKey, bytes: [0])
                rolledBackIndices.insert(fan.index)
            }
            fanMode = .auto
            let keysList = failedKeys.joined(separator: ", ")
            lastError = "SMC rejected fan write (\(keysList)); rolled back fans to Auto."
            log("SMC rejected fan write (\(keysList)) for mode \(mode); rolled back to Auto")
            return
        }
        fanMode = mode
    }

    private func restoreFansToAuto() {
        for fan in fans {
            _ = writeRaw(fan.modeKey, bytes: [0])
        }
        fanMode = .auto
    }

    private func writeFanTargetRPM(fan: FanSpec, rpm: Double) -> Bool {
        if fan.targetType == Self.fltFourCC && fan.targetSize == 4 {
            var leBits = Float(rpm).bitPattern.littleEndian
            let bytes = withUnsafeBytes(of: &leBits) { Array($0) }
            return writeRaw(fan.targetKey, bytes: bytes)
        }
        if fan.targetType == Self.fpe2FourCC && fan.targetSize == 2 {
            let encoded = UInt16(min(max((rpm * 4.0).rounded(), 0), Double(UInt16.max)))
            return writeRaw(fan.targetKey, bytes: [UInt8((encoded >> 8) & 0xFF), UInt8(encoded & 0xFF)])
        }
        return false
    }

    // MARK: - Discovery & Sensors (Apple Silicon)

    private static func discoverFans(using backend: any SMCHardwareBackend) -> [FanSpec] {
        guard let rawCount = backend.readNumber("FNum"), rawCount.isFinite else {
            return []
        }
        let count = min(max(Int(rawCount.rounded()), 0), 8)
        var specs: [FanSpec] = []
        for idx in 0..<count {
            guard let minVal = backend.readNumber("F\(idx)Mn"),
                  let maxVal = backend.readNumber("F\(idx)Mx"),
                  minVal.isFinite, maxVal.isFinite, maxVal > 0 else {
                continue
            }

            let modeKey: String
            if probeKey("F\(idx)md", allowedSizes: [1], requireWritable: true, using: backend) != nil {
                modeKey = "F\(idx)md"
            } else if probeKey("F\(idx)Md", allowedSizes: [1], requireWritable: true, using: backend) != nil {
                modeKey = "F\(idx)Md"
            } else {
                continue
            }

            let targetKey = "F\(idx)Tg"
            guard let targetInfo = backend.getKeyInfoWithAttributes(targetKey),
                  SMCHardwareSafetyPolicy.isKeyWritable(attributes: targetInfo.attributes) else {
                continue
            }

            specs.append(FanSpec(
                index: idx,
                minRPM: max(minVal, 0),
                maxRPM: max(maxVal, minVal),
                modeKey: modeKey,
                targetKey: targetKey,
                targetType: targetInfo.type,
                targetSize: targetInfo.size
            ))
        }
        return specs
    }

    private static func discoverThermalKeys(using backend: any SMCHardwareBackend) -> [String] {
        let scalarTypes: Set<UInt32> = [fltFourCC, sp78FourCC, fpe2FourCC]
        guard let count = backend.getKeyCount(), count > 0, count < 16_384 else {
            return fallbackAppleSiliconThermalKeys
        }
        var found: [String] = []
        for index in 0..<count {
            guard let key = backend.getKeyAtIndex(index) else { continue }
            guard key.hasPrefix("Tp") || key.hasPrefix("Tg") else { continue }
            guard let info = backend.getKeyInfoWithAttributes(key),
                  scalarTypes.contains(info.type) else { continue }
            if let sample = backend.readNumber(key), sample.isFinite, sample > 1, sample < 150 {
                found.append(key)
            }
        }
        let sorted = found.sorted()
        guard sorted.count > 24 else { return sorted }
        var sampled: [String] = []
        let last = sorted.count - 1
        for i in 0..<24 {
            let idx = Int((Double(i) * Double(last) / 23.0).rounded())
            sampled.append(sorted[min(max(idx, 0), last)])
        }
        return sampled
    }

    private static func probeKey(
        _ key: String,
        allowedSizes: Set<UInt8>,
        requireWritable: Bool = false,
        using backend: any SMCHardwareBackend
    ) -> (key: String, size: UInt8)? {
        guard let info = backend.getKeyInfoWithAttributes(key),
              allowedSizes.contains(info.size) else {
            return nil
        }
        if requireWritable && !SMCHardwareSafetyPolicy.isKeyWritable(attributes: info.attributes) {
            return nil
        }
        return (key, info.size)
    }

    private static func probeFirmwareLimitKey(
        using backend: any SMCHardwareBackend
    ) -> (key: String, size: UInt8)? {
        if let info = probeKey("CHLS", allowedSizes: [1, 2], requireWritable: true, using: backend) {
            return info
        }
        if let info = probeKey("CHLT", allowedSizes: [1, 2, 3, 4], requireWritable: true, using: backend) {
            return info
        }
        return nil
    }

    private static func probeChargeInhibitKey(
        using backend: any SMCHardwareBackend
    ) -> ChargeInhibitKey? {
        if let info = probeKey("CHTE", allowedSizes: [4], requireWritable: true, using: backend) {
            return .chte(size: info.size)
        }
        if probeKey("CH0B", allowedSizes: [1], requireWritable: true, using: backend) != nil
            && probeKey("CH0C", allowedSizes: [1], requireWritable: true, using: backend) != nil {
            return .ch0bc
        }
        if let info = probeKey("CH0J", allowedSizes: [1, 4], requireWritable: true, using: backend) {
            return .ch0j(size: info.size)
        }
        return nil
    }

    private static func probeAdapterInhibitKey(
        using backend: any SMCHardwareBackend
    ) -> AdapterInhibitKey? {
        if let info = probeKey("CHIE", allowedSizes: [1], requireWritable: true, using: backend) {
            return .chie(size: info.size)
        }
        if let info = probeKey("CH0I", allowedSizes: [1], requireWritable: true, using: backend) {
            return .ch0i(size: info.size)
        }
        return nil
    }

    private func readHardwareChargeLimitPercent() -> Int? {
        let keys = ["CHLT", "CHLS", "B0UC", "BMSC", "CHWA"]
        for key in keys {
            guard let bytes = backend.readRaw(key, maxLength: 8) else { continue }
            if let decoded = SMCHardwareSafetyPolicy.decodeChargeLimitPercent(key: key, bytes: bytes) {
                return decoded
            }
        }
        return nil
    }

    private func hottestTemperatureCelsius() -> Double? {
        var hottest: Double?
        for key in thermalKeys {
            if let val = backend.readNumber(key),
               val.isFinite, val > 1, val < 150 {
                if let current = hottest {
                    if val > current { hottest = val }
                } else {
                    hottest = val
                }
            }
        }
        return hottest
    }

    private func writeRaw(_ key: String, bytes: [UInt8]) -> Bool {
        let ok = backend.writeRaw(key, bytes: bytes)
        if !ok {
            let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
            log("SMC writeRaw failed for key '\(key)' bytes=[\(hex)]")
        }
        return ok
    }

    private func log(_ message: String) {
        logSink?(message)
    }
}
