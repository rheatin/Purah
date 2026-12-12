// Sources/PurahSMCHelper/main.swift
import Foundation
import CryptoKit
import IOKit
import Security
@preconcurrency import XPC
import PurahSMC

// MARK: - Wire Models (mirrors PurahCore HardwareControlModels)

enum SMCChargeControlMode: Codable, Equatable {
    case systemDefault
    case chargeLimit(percent: Int)
    case forceDischarge(targetPercent: Int)
}

enum SMCFanControlMode: Codable, Equatable {
    case auto
    case presetSilent
    case presetCool
    case presetMax
    case manual(ratio: Double)

    var targetRatio: Double? {
        switch self {
        case .auto: return nil
        case .presetSilent: return 0.20
        case .presetCool: return 0.65
        case .presetMax: return 1.00
        case .manual(let ratio): return min(max(ratio.isFinite ? ratio : 0.0, 0.0), 1.0)
        }
    }
}

enum SMCHelperCommand: Codable, Equatable {
    case ping
    case setChargeMode(SMCChargeControlMode)
    case setFanMode(SMCFanControlMode)
    case restoreAllDefaults
}

struct SMCHelperStatus: Codable, Equatable {
    var isConnected: Bool
    var chargeMode: SMCChargeControlMode
    var fanMode: SMCFanControlMode
    var thermalFuseTripped: Bool
    var supportedChargeControl: Bool
    var fanCount: Int
    var lastError: String?
}

// MARK: - Code Signature Verification Gate

enum PeerCodeVerifier {
    private static let requiredAppIdentifier = "com.rheatin.purah"

    private static let selfLeafCertSHA1: Data? = {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else {
            return nil
        }
        return leafCertificateSHA1(for: selfCode)
    }()

    static func verify(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        var guestCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guestCode) == errSecSuccess,
              let guestCode else {
            return false
        }

        var requirement: SecRequirement?
        let reqString = "identifier \"\(requiredAppIdentifier)\"" as CFString
        guard SecRequirementCreateWithString(reqString, [], &requirement) == errSecSuccess,
              let requirement else {
            return false
        }
        guard SecCodeCheckValidity(guestCode, [], requirement) == errSecSuccess else {
            return false
        }

        if let expectedSHA1 = selfLeafCertSHA1 {
            guard let peerSHA1 = leafCertificateSHA1(for: guestCode),
                  peerSHA1 == expectedSHA1 else {
                return false
            }
        }
        return true
    }

    private static func leafCertificateSHA1(for code: SecCode) -> Data? {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certs.first else {
            return nil
        }
        let certData = SecCertificateCopyData(leaf) as Data
        let digest = Insecure.SHA1.hash(data: certData)
        return Data(digest)
    }
}

// MARK: - Dynamic AppleSMC Driver

/// All state is serialized exclusively on `daemonQueue`.
final class SMCHardwareController: @unchecked Sendable {
    private struct FanSpec {
        let index: Int
        let minRPM: Double
        let maxRPM: Double
        let modeKey: String?
        let targetKey: String
        let targetType: UInt32
        let targetSize: UInt8
    }

    private enum ChargeInhibitKey {
        case chte(size: UInt8)
        case ch0bc
        case ch0j(size: UInt8)
    }

    private enum AdapterInhibitKey {
        case chie(size: UInt8)
        case ch0i(size: UInt8)
    }

    private static let fltFourCC: UInt32 = 0x666c7420
    private static let sp78FourCC: UInt32 = 0x73703738
    private static let fpe2FourCC: UInt32 = 0x66706532
    private static let thermalFuseThresholdCelsius: Double = 92.0
    private static let heartbeatTimeoutSeconds: TimeInterval = 20.0

    private let fans: [FanSpec]
    private let legacyFanBitmaskAvailable: Bool
    private let thermalKeys: [String]
    private let firmwareLimitKey: (key: String, size: UInt8)?
    private let chargeInhibitKey: ChargeInhibitKey?
    private let adapterInhibitKey: AdapterInhibitKey?

    private var chargeMode: SMCChargeControlMode = .systemDefault
    private var fanMode: SMCFanControlMode = .auto
    private var thermalFuseTripped: Bool = false
    private var currentlyInhibitingCharge: Bool = false
    private var lastError: String?
    private var lastClientContact: Date = Date()

    var supportedChargeControl: Bool {
        firmwareLimitKey != nil || chargeInhibitKey != nil || adapterInhibitKey != nil
    }

    init() {
        self.fans = Self.discoverFans()
        var fsType: UInt32 = 0
        var fsSize: UInt8 = 0
        self.legacyFanBitmaskAvailable = "FS! ".withCString {
            purah_smc_get_key_info($0, &fsType, &fsSize) == 1 && fsSize == 2
        }
        self.thermalKeys = Self.discoverThermalKeys()
        self.firmwareLimitKey = Self.probeKey("CHLS", allowedSizes: [1, 2])
        self.chargeInhibitKey = Self.probeChargeInhibitKey()
        self.adapterInhibitKey = Self.probeAdapterInhibitKey()
    }

    func handle(_ command: SMCHelperCommand) -> SMCHelperStatus {
        lastClientContact = Date()
        lastError = nil
        switch command {
        case .ping:
            break
        case .setChargeMode(let mode):
            applyChargeMode(mode)
        case .setFanMode(let mode):
            thermalFuseTripped = false
            applyFanMode(mode)
        case .restoreAllDefaults:
            restoreAllDefaults()
        }
        return currentStatus()
    }

    func currentStatus() -> SMCHelperStatus {
        SMCHelperStatus(
            isConnected: true,
            chargeMode: chargeMode,
            fanMode: fanMode,
            thermalFuseTripped: thermalFuseTripped,
            supportedChargeControl: supportedChargeControl,
            fanCount: fans.count,
            lastError: lastError
        )
    }

    func runThermalAndHeartbeatWatchdog() {
        let now = Date()
        let clientTimedOut = now.timeIntervalSince(lastClientContact) > Self.heartbeatTimeoutSeconds
        if clientTimedOut {
            if fanMode != .auto {
                restoreFansToAuto()
            }
            if case .forceDischarge = chargeMode {
                setAdapterInhibit(false)
                setChargeInhibit(false)
                writeFirmwareChargeLimit(100)
                chargeMode = .systemDefault
            }
            return
        }

        guard fanMode != .auto else { return }
        if let hottest = hottestTemperatureCelsius(),
           hottest >= Self.thermalFuseThresholdCelsius {
            restoreFansToAuto()
            thermalFuseTripped = true
            lastError = String(format: "Thermal fuse tripped at %.1f °C; fans restored to Auto.", hottest)
        }
    }

    func runChargeHysteresisTick() {
        guard chargeMode != .systemDefault else { return }
        guard let batteryLevel = readBatteryCurrentCapacity() else { return }
        evaluateAndApplyChargeHardware(batteryLevel: batteryLevel)
    }

    func restoreAllDefaults() {
        restoreFansToAuto()
        setAdapterInhibit(false)
        setChargeInhibit(false)
        writeFirmwareChargeLimit(100)
        chargeMode = .systemDefault
        currentlyInhibitingCharge = false
        thermalFuseTripped = false
    }

    // MARK: - Charge Control

    private func applyChargeMode(_ mode: SMCChargeControlMode) {
        switch mode {
        case .systemDefault:
            setAdapterInhibit(false)
            setChargeInhibit(false)
            writeFirmwareChargeLimit(100)
            chargeMode = .systemDefault
            currentlyInhibitingCharge = false
        case .chargeLimit(let percent):
            let bounded = min(max(percent, 60), 95)
            chargeMode = .chargeLimit(percent: bounded)
            setAdapterInhibit(false)
            writeFirmwareChargeLimit(bounded)
            if let level = readBatteryCurrentCapacity() {
                evaluateAndApplyChargeHardware(batteryLevel: level)
            }
        case .forceDischarge(let target):
            let bounded = min(max(target, 20), 80)
            chargeMode = .forceDischarge(targetPercent: bounded)
            if let level = readBatteryCurrentCapacity() {
                evaluateAndApplyChargeHardware(batteryLevel: level)
            } else {
                setAdapterInhibit(true)
            }
        }
    }

    private func evaluateAndApplyChargeHardware(batteryLevel: Int) {
        let clampedLevel = min(max(batteryLevel, 0), 100)
        switch chargeMode {
        case .systemDefault:
            setAdapterInhibit(false)
            setChargeInhibit(false)
            writeFirmwareChargeLimit(100)
            currentlyInhibitingCharge = false
        case .chargeLimit(let limit):
            let bounded = min(max(limit, 20), 95)
            setAdapterInhibit(false)
            writeFirmwareChargeLimit(bounded)
            if clampedLevel >= bounded {
                setChargeInhibit(true)
                currentlyInhibitingCharge = true
            } else if clampedLevel <= bounded - 3 {
                setChargeInhibit(false)
                currentlyInhibitingCharge = false
            }
        case .forceDischarge(let target):
            let floor = min(max(target, 20), 80)
            if clampedLevel <= floor {
                setAdapterInhibit(false)
                writeFirmwareChargeLimit(floor)
                setChargeInhibit(true)
                currentlyInhibitingCharge = true
                chargeMode = .chargeLimit(percent: floor)
            } else {
                writeFirmwareChargeLimit(floor)
                setChargeInhibit(true)
                setAdapterInhibit(true)
                currentlyInhibitingCharge = true
            }
        }
    }

    private func writeFirmwareChargeLimit(_ percent: Int) {
        guard let keyInfo = firmwareLimitKey else { return }
        let clamped = UInt8(min(max(percent, 20), 100))
        var bytes = [UInt8](repeating: 0, count: Int(keyInfo.size))
        bytes[0] = clamped
        _ = writeRaw(keyInfo.key, bytes: bytes)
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
        guard let ratio = mode.targetRatio else {
            restoreFansToAuto()
            return
        }

        var bitmask: UInt16 = 0
        var anyFailed = false
        for fan in fans {
            if let modeKey = fan.modeKey {
                if !writeRaw(modeKey, bytes: [1]) {
                    anyFailed = true
                }
            } else {
                bitmask |= UInt16(1 << fan.index)
            }
            let targetRPM = fan.minRPM + (fan.maxRPM - fan.minRPM) * ratio
            let clamped = min(max(targetRPM, fan.minRPM), fan.maxRPM)
            if !writeFanTargetRPM(fan: fan, rpm: clamped) {
                anyFailed = true
            }
        }
        if bitmask != 0 && legacyFanBitmaskAvailable {
            let hi = UInt8((bitmask >> 8) & 0xFF)
            let lo = UInt8(bitmask & 0xFF)
            if !writeRaw("FS! ", bytes: [hi, lo]) {
                anyFailed = true
            }
        }

        if anyFailed {
            lastError = "One or more SMC fan keys rejected writes."
        }
        fanMode = mode
    }

    private func restoreFansToAuto() {
        for fan in fans {
            if let modeKey = fan.modeKey {
                _ = writeRaw(modeKey, bytes: [0])
            }
        }
        if legacyFanBitmaskAvailable {
            _ = writeRaw("FS! ", bytes: [0, 0])
        }
        fanMode = .auto
    }

    private func writeFanTargetRPM(fan: FanSpec, rpm: Double) -> Bool {
        if fan.targetType == Self.fltFourCC && fan.targetSize == 4 {
            var floatValue = Float(rpm)
            let bytes = withUnsafeBytes(of: &floatValue) { Array($0) }
            return writeRaw(fan.targetKey, bytes: bytes)
        }
        if fan.targetType == Self.fpe2FourCC && fan.targetSize == 2 {
            let encoded = UInt16(min(max((rpm * 4.0).rounded(), 0), Double(UInt16.max)))
            return writeRaw(fan.targetKey, bytes: [UInt8((encoded >> 8) & 0xFF), UInt8(encoded & 0xFF)])
        }
        return false
    }

    // MARK: - Discovery & Probes

    private static func discoverFans() -> [FanSpec] {
        var rawCount = 0.0
        guard "FNum".withCString({ purah_smc_read_number($0, &rawCount) == 1 }) else {
            return []
        }
        let count = min(max(Int(rawCount.rounded()), 0), 8)
        var specs: [FanSpec] = []
        for idx in 0..<count {
            var minVal = 0.0
            var maxVal = 0.0
            let hasMin = "F\(idx)Mn".withCString { purah_smc_read_number($0, &minVal) == 1 }
            let hasMax = "F\(idx)Mx".withCString { purah_smc_read_number($0, &maxVal) == 1 }
            guard hasMin, hasMax, maxVal > 0 else { continue }

            let modeKey: String?
            if probeKey("F\(idx)md", allowedSizes: [1]) != nil {
                modeKey = "F\(idx)md"
            } else if probeKey("F\(idx)Md", allowedSizes: [1]) != nil {
                modeKey = "F\(idx)Md"
            } else {
                modeKey = nil
            }

            let targetKey = "F\(idx)Tg"
            var targetType: UInt32 = 0
            var targetSize: UInt8 = 0
            guard targetKey.withCString({ purah_smc_get_key_info($0, &targetType, &targetSize) == 1 }) else {
                continue
            }

            specs.append(FanSpec(
                index: idx,
                minRPM: max(minVal, 0),
                maxRPM: max(maxVal, minVal),
                modeKey: modeKey,
                targetKey: targetKey,
                targetType: targetType,
                targetSize: targetSize
            ))
        }
        return specs
    }

    private static func discoverThermalKeys() -> [String] {
        let scalarTypes: Set<UInt32> = [fltFourCC, sp78FourCC, fpe2FourCC]
        var count: UInt32 = 0
        guard purah_smc_get_key_count(&count) == 1, count > 0, count < 16_384 else {
            return ["Tp01", "Tp05", "Tp09", "Tp0A", "Tg08", "Tg0C", "TC0P", "TG0P"]
        }
        var found: [String] = []
        var buf = [CChar](repeating: 0, count: 5)
        for index in 0..<count {
            guard purah_smc_get_key_at_index(index, &buf, nil, nil) == 1 else { continue }
            let key = buf.withUnsafeBufferPointer { ptr -> String in
                guard let base = ptr.baseAddress else { return "" }
                return String(cString: base)
            }
            guard key.hasPrefix("Tp") || key.hasPrefix("Tg") || key == "TC0P" || key == "TG0P" else {
                continue
            }
            var dataType: UInt32 = 0
            var dataSize: UInt8 = 0
            let ok = key.withCString { purah_smc_get_key_info($0, &dataType, &dataSize) == 1 }
            guard ok, scalarTypes.contains(dataType) else { continue }
            var sample = 0.0
            if key.withCString({ purah_smc_read_number($0, &sample) == 1 }), sample > 1, sample < 150 {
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

    private static func probeKey(_ key: String, allowedSizes: Set<UInt8>) -> (key: String, size: UInt8)? {
        var type: UInt32 = 0
        var size: UInt8 = 0
        let ok = key.withCString { purah_smc_get_key_info($0, &type, &size) == 1 }
        guard ok, allowedSizes.contains(size) else { return nil }
        return (key, size)
    }

    private static func probeChargeInhibitKey() -> ChargeInhibitKey? {
        if let info = probeKey("CHTE", allowedSizes: [4]) {
            return .chte(size: info.size)
        }
        if probeKey("CH0B", allowedSizes: [1]) != nil && probeKey("CH0C", allowedSizes: [1]) != nil {
            return .ch0bc
        }
        if let info = probeKey("CH0J", allowedSizes: [1, 4]) {
            return .ch0j(size: info.size)
        }
        return nil
    }

    private static func probeAdapterInhibitKey() -> AdapterInhibitKey? {
        if let info = probeKey("CHIE", allowedSizes: [1]) {
            return .chie(size: info.size)
        }
        if let info = probeKey("CH0I", allowedSizes: [1]) {
            return .ch0i(size: info.size)
        }
        return nil
    }

    private func hottestTemperatureCelsius() -> Double? {
        var hottest: Double?
        for key in thermalKeys {
            var val = 0.0
            if key.withCString({ purah_smc_read_number($0, &val) == 1 }),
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

    private func readBatteryCurrentCapacity() -> Int? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = props?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return (dict["CurrentCapacity"] as? NSNumber)?.intValue
    }

    private func writeRaw(_ key: String, bytes: [UInt8]) -> Bool {
        key.withCString { keyPtr in
            bytes.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return false }
                return purah_smc_write_raw(keyPtr, base, UInt8(bytes.count)) == 1
            }
        }
    }
}

// MARK: - Daemon Entrypoint

func startDaemon() -> Never {
    let daemonQueue = DispatchQueue(label: "com.rheatin.purah.smc-helper.daemon")
    let controller = SMCHardwareController()

    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)

    let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: daemonQueue)
    sigTermSource.setEventHandler {
        controller.restoreAllDefaults()
        exit(0)
    }
    sigTermSource.resume()

    let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: daemonQueue)
    sigIntSource.setEventHandler {
        controller.restoreAllDefaults()
        exit(0)
    }
    sigIntSource.resume()

    let watchdogTimer = DispatchSource.makeTimerSource(queue: daemonQueue)
    watchdogTimer.schedule(deadline: .now() + 2, repeating: .seconds(2))
    watchdogTimer.setEventHandler {
        controller.runThermalAndHeartbeatWatchdog()
    }
    watchdogTimer.resume()

    let chargeTimer = DispatchSource.makeTimerSource(queue: daemonQueue)
    chargeTimer.schedule(deadline: .now() + 5, repeating: .seconds(5))
    chargeTimer.setEventHandler {
        controller.runChargeHysteresisTick()
    }
    chargeTimer.resume()

    let listener = xpc_connection_create_mach_service(
        "com.rheatin.purah.smc-helper",
        daemonQueue,
        UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER)
    )

    xpc_connection_set_event_handler(listener) { event in
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        let peer = event
        let peerPID = xpc_connection_get_pid(peer)
        guard PeerCodeVerifier.verify(pid: peerPID) else {
            xpc_connection_cancel(peer)
            return
        }

        xpc_connection_set_target_queue(peer, daemonQueue)
        xpc_connection_set_event_handler(peer) { message in
            guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { return }
            var length: Int = 0
            guard let bytes = xpc_dictionary_get_data(message, "payload", &length), length > 0 else {
                return
            }
            let data = Data(bytes: bytes, count: length)
            guard let command = try? JSONDecoder().decode(SMCHelperCommand.self, from: data) else {
                return
            }
            let status = controller.handle(command)
            if let reply = xpc_dictionary_create_reply(message),
               let encoded = try? JSONEncoder().encode(status) {
                encoded.withUnsafeBytes { rawBuf in
                    if let base = rawBuf.baseAddress {
                        xpc_dictionary_set_data(reply, "payload", base, rawBuf.count)
                    }
                }
                xpc_connection_send_message(peer, reply)
            }
        }
        xpc_connection_resume(peer)
    }
    xpc_connection_resume(listener)

    dispatchMain()
}

startDaemon()
