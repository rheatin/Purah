import Testing
import Foundation
import os
@testable import PurahCore
import PurahSMCProtocol

// MARK: - Isolated Mock Apple Silicon SMC Backend (Never Touches Real Hardware)

private final class MockSMCHardwareBackend: SMCHardwareBackend, @unchecked Sendable {
    struct State {
        var keyInfos: [String: SMCKeyInfo] = [:]
        var rawValues: [String: [UInt8]] = [:]
        var numberValues: [String: Double] = [:]
        var keyOrder: [String] = []
        var failWriteKeys: Set<String> = []
        var writeLog: [(key: String, bytes: [UInt8])] = []
        var batteryCapacity: Int? = 85
        var currentDate: Date = Date(timeIntervalSince1970: 1_700_000_000)
        var idleExitCount: Int = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(configure: (inout State) -> Void = { _ in }) {
        var state = State()
        configure(&state)
        self.lock = OSAllocatedUnfairLock(initialState: state)
    }

    func mutate(_ block: @Sendable (inout State) -> Void) {
        lock.withLock(block)
    }

    var writeLog: [(key: String, bytes: [UInt8])] {
        lock.withLock { $0.writeLog }
    }

    var idleExitCount: Int {
        lock.withLock { $0.idleExitCount }
    }

    func getKeyInfoWithAttributes(_ key: String) -> SMCKeyInfo? {
        lock.withLock { $0.keyInfos[key] }
    }

    func readRaw(_ key: String, maxLength: Int) -> [UInt8]? {
        lock.withLock { state in
            guard let bytes = state.rawValues[key] else { return nil }
            return Array(bytes.prefix(maxLength))
        }
    }

    func writeRaw(_ key: String, bytes: [UInt8]) -> Bool {
        lock.withLock { state in
            state.writeLog.append((key: key, bytes: bytes))
            if state.failWriteKeys.contains(key) {
                return false
            }
            state.rawValues[key] = bytes
            return true
        }
    }

    func readNumber(_ key: String) -> Double? {
        lock.withLock { $0.numberValues[key] }
    }

    func getKeyCount() -> UInt32? {
        lock.withLock { state in
            state.keyOrder.isEmpty ? nil : UInt32(state.keyOrder.count)
        }
    }

    func getKeyAtIndex(_ index: UInt32) -> String? {
        lock.withLock { state in
            let idx = Int(index)
            guard idx >= 0, idx < state.keyOrder.count else { return nil }
            return state.keyOrder[idx]
        }
    }

    func readBatteryCurrentCapacity() -> Int? {
        lock.withLock { $0.batteryCapacity }
    }

    func now() -> Date {
        lock.withLock { $0.currentDate }
    }

    func requestIdleExit() {
        lock.withLock { $0.idleExitCount += 1 }
    }

    /// Configures a standard Apple Silicon Mac with `fanCount` fans (`F<idx>Md` + `F<idx>Tg`)
    /// and two Apple Silicon thermal sensors (`Tp01`, `Tg08`).
    static func appleSiliconWithFans(
        fanCount: Int,
        initialTempCelsius: Double = 52.0,
        configureExtra: (inout State) -> Void = { _ in }
    ) -> MockSMCHardwareBackend {
        MockSMCHardwareBackend { state in
            state.numberValues["FNum"] = Double(fanCount)
            for idx in 0..<fanCount {
                state.numberValues["F\(idx)Mn"] = 1200.0
                state.numberValues["F\(idx)Mx"] = 5200.0
                state.keyInfos["F\(idx)Md"] = SMCKeyInfo(type: 0x75693820, size: 1, attributes: 0xd0)
                state.rawValues["F\(idx)Md"] = [0x00]
                state.keyInfos["F\(idx)Tg"] = SMCKeyInfo(
                    type: SMCHardwareController.fltFourCC,
                    size: 4,
                    attributes: 0xd0
                )
            }
            state.keyOrder = ["Tp01", "Tg08"]
            state.keyInfos["Tp01"] = SMCKeyInfo(type: SMCHardwareController.fltFourCC, size: 4, attributes: 0x80)
            state.keyInfos["Tg08"] = SMCKeyInfo(type: SMCHardwareController.fltFourCC, size: 4, attributes: 0x80)
            state.numberValues["Tp01"] = initialTempCelsius
            state.numberValues["Tg08"] = initialTempCelsius - 3.0
            configureExtra(&state)
        }
    }
}

// MARK: - Phase 4.2 SMC Hardening & Shared Protocol Tests

@Suite("SMC Helper Hardening & Shared Protocol Tests")
struct SMCHelperHardeningTests {

    // MARK: - 1. PurahSMCProtocol Wire Round-Trips & Malformed XPC Payloads

    @Test("PurahSMCProtocol wire codec round-trips commands, statuses, capabilities, and legacy JSON")
    func testWireCodecRoundTripAndLegacyDecoding() throws {
        let commands: [SMCHelperCommand] = [
            .ping,
            .setChargeMode(.systemDefault),
            .setChargeMode(.chargeLimit(percent: 80)),
            .setChargeMode(.forceDischarge(targetPercent: 60)),
            .setFanMode(.auto),
            .setFanMode(.presetSilent),
            .setFanMode(.presetCool),
            .setFanMode(.presetMax),
            .setFanMode(.manual(ratio: 0.42)),
            .restoreAllDefaults
        ]

        for command in commands {
            let encoded = try SMCHelperWireCodec.encodeCommand(command)
            let decoded = try SMCHelperWireCodec.decodeCommand(from: encoded)
            #expect(decoded == command)
        }

        let capabilities: [SMCChargeControlCapability] = [.unsupported, .fixed80PercentOnly, .fullRange]
        for capability in capabilities {
            let status = SMCHelperStatus(
                isConnected: true,
                chargeMode: capability == .fixed80PercentOnly ? .chargeLimit(percent: 80) : .systemDefault,
                fanMode: .presetSilent,
                thermalFuseTripped: false,
                supportedChargeControl: capability != .unsupported,
                fanCount: 2,
                lastError: nil,
                activeHardwareLimitPercent: capability == .fixed80PercentOnly ? 80 : 100,
                chargeControlCapability: capability
            )
            let encoded = try SMCHelperWireCodec.encodeStatus(status)
            let decoded = try SMCHelperWireCodec.decodeStatus(from: encoded)
            #expect(decoded == status)
            #expect(decoded.chargeControlCapability == capability)
        }

        // Pre-upgrade helper JSON omitting `chargeControlCapability` must still decode cleanly.
        let legacyJSON = Data("""
        {
          "isConnected": true,
          "chargeMode": { "systemDefault": {} },
          "fanMode": { "auto": {} },
          "thermalFuseTripped": false,
          "supportedChargeControl": true,
          "fanCount": 2,
          "activeHardwareLimitPercent": 100
        }
        """.utf8)
        let decodedLegacy = try SMCHelperWireCodec.decodeStatus(from: legacyJSON)
        #expect(decodedLegacy.isConnected)
        #expect(decodedLegacy.supportedChargeControl)
        #expect(decodedLegacy.chargeControlCapability == .fullRange)

        #expect(throws: SMCHelperWireError.missingPayload) {
            _ = try SMCHelperWireCodec.decodeCommand(from: Data())
        }
        #expect(throws: SMCHelperWireError.invalidCommandPayload) {
            _ = try SMCHelperWireCodec.decodeCommand(from: Data("{bad json".utf8))
        }
        #expect(throws: SMCHelperWireError.missingPayload) {
            _ = try SMCHelperWireCodec.decodeStatus(from: Data())
        }
        #expect(throws: SMCHelperWireError.invalidStatusPayload) {
            _ = try SMCHelperWireCodec.decodeStatus(from: Data("[]".utf8))
        }
    }

    @Test("SMCHardwareController.dispatchRawPayload always returns an explicit error reply on malformed or missing XPC payloads")
    func testMalformedXPCMessagesAlwaysProduceExplicitErrorReply() throws {
        let backend = MockSMCHardwareBackend.appleSiliconWithFans(fanCount: 1)
        let controller = SMCHardwareController(backend: backend)

        // Put fan in manual mode first to verify malformed requests do not corrupt state.
        let validReply = controller.dispatchRawPayload(
            try SMCHelperWireCodec.encodeCommand(.setFanMode(.presetSilent))
        )
        #expect(!validReply.isMalformedRequest)
        #expect(validReply.errorMessage == nil)
        #expect(validReply.status.fanMode == .presetSilent)

        // 1. Nil payload
        let missingReply = controller.dispatchRawPayload(nil)
        #expect(missingReply.isMalformedRequest)
        #expect(missingReply.errorMessage != nil)
        #expect(missingReply.status.lastError != nil)
        #expect(missingReply.status.fanMode == .presetSilent)
        let decodedMissing = try SMCHelperWireCodec.decodeStatus(from: try #require(missingReply.payloadData))
        #expect(decodedMissing.lastError == missingReply.errorMessage)

        // 2. Empty payload
        let emptyReply = controller.dispatchRawPayload(Data())
        #expect(emptyReply.isMalformedRequest)
        #expect(emptyReply.errorMessage != nil)
        #expect(emptyReply.payloadData != nil)

        // 3. Unrecognized/malformed command JSON
        let badCommandReply = controller.dispatchRawPayload(Data("{\"unknownCommand\":{}}".utf8))
        #expect(badCommandReply.isMalformedRequest)
        #expect(badCommandReply.errorMessage != nil)
        #expect(badCommandReply.status.fanMode == .presetSilent)
        let decodedBad = try SMCHelperWireCodec.decodeStatus(from: try #require(badCommandReply.payloadData))
        #expect(decodedBad.lastError == badCommandReply.errorMessage)
    }

    // MARK: - 2. XPC Timeout Error Handling

    @Test("HardwareControlService enforces finite XPC reply timeout and un-wedges inFlightRefreshTask")
    @MainActor
    func testXPCTimeoutErrorHandlingAndRecovery() async {
        let shouldHang = OSAllocatedUnfairLock(initialState: true)
        let disconnectCount = OSAllocatedUnfairLock(initialState: 0)
        let sendCount = OSAllocatedUnfairLock(initialState: 0)

        let controller = SMCDaemonController(
            status: { .enabled },
            register: {},
            unregister: {}
        )
        let transport = SMCHelperXPCTransport(
            send: { _ in
                sendCount.withLock { $0 += 1 }
                if shouldHang.withLock({ $0 }) {
                    // Simulate a wedged XPC reply that ignores cooperative cancellation.
                    try? await Task.sleep(for: .seconds(30))
                    return nil
                }
                return SMCHelperStatus(
                    isConnected: true,
                    supportedChargeControl: true,
                    fanCount: 2,
                    chargeControlCapability: .fullRange
                )
            },
            disconnect: {
                disconnectCount.withLock { $0 += 1 }
            }
        )

        let service = HardwareControlService(
            daemonController: controller,
            transport: transport,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { true },
            replyTimeoutSeconds: 0.08
        )

        // Two concurrent refresh callers share inFlightRefreshTask; both must unblock quickly on timeout.
        async let firstCall = service.refreshHelperStatus()
        async let secondCall = service.refreshHelperStatus()
        let (firstStatus, secondStatus) = await (firstCall, secondCall)

        #expect(!firstStatus.isConnected)
        #expect(!secondStatus.isConnected)
        #expect(firstStatus.lastError?.lowercased().contains("timed out") == true)
        #expect(disconnectCount.withLock { $0 } >= 1)

        // Once the daemon recovers, a subsequent refresh must NOT stay wedged and must succeed.
        shouldHang.withLock { $0 = false }
        let recovered = await service.refreshHelperStatus()
        #expect(recovered.isConnected)
        #expect(recovered.lastError == nil)
        #expect(recovered.fanCount == 2)
    }

    // MARK: - 3. Fan Manual-Mode Rollback on F*Tg Write Failure

    @Test("applyFanMode immediately rolls back F<idx>Md to 0 (Auto) when F<idx>Tg write fails")
    func testFanManualModeRollbackOnTargetWriteFailure() {
        // Single-fan failure case: F0Md=1 succeeds, F0Tg fails -> immediate F0Md=0 rollback.
        let singleBackend = MockSMCHardwareBackend.appleSiliconWithFans(fanCount: 1) { state in
            state.failWriteKeys.insert("F0Tg")
        }
        let singleController = SMCHardwareController(backend: singleBackend)

        let status = singleController.handle(.setFanMode(.presetMax))
        #expect(status.fanMode == .auto)
        #expect(status.lastError?.contains("F0Tg") == true)

        let singleWrites = singleBackend.writeLog
        #expect(singleWrites.count == 3)
        #expect(singleWrites[0].key == "F0Md" && singleWrites[0].bytes == [0x01])
        #expect(singleWrites[1].key == "F0Tg")
        #expect(singleWrites[2].key == "F0Md" && singleWrites[2].bytes == [0x00])
        #expect(singleBackend.readRaw("F0Md", maxLength: 1) == [0x00])

        // Dual-fan partial failure case: Fan 0 succeeds, Fan 1 sets F1Md=1 then fails F1Tg -> BOTH fans roll back to 0.
        let dualBackend = MockSMCHardwareBackend.appleSiliconWithFans(fanCount: 2) { state in
            state.failWriteKeys.insert("F1Tg")
        }
        let dualController = SMCHardwareController(backend: dualBackend)

        let dualStatus = dualController.handle(.setFanMode(.presetCool))
        #expect(dualStatus.fanMode == .auto)
        #expect(dualStatus.lastError?.contains("F1Tg") == true)
        #expect(dualBackend.readRaw("F0Md", maxLength: 1) == [0x00])
        #expect(dualBackend.readRaw("F1Md", maxLength: 1) == [0x00])

        let rollbackWrites = dualBackend.writeLog.filter { $0.bytes == [0x00] }.map(\.key)
        #expect(rollbackWrites == ["F1Md", "F0Md"])
    }

    // MARK: - 4. Unreadable-Sensor Thermal Fuse Fail-Safe

    @Test("Thermal watchdog fail-safes to Auto when fanMode != .auto and sensors become unreadable")
    func testUnreadableSensorThermalFuseFailSafe() {
        // Pure policy checks
        #expect(
            SMCHardwareSafetyPolicy.evaluateThermalWatchdog(fanMode: .auto, hottestTemperatureCelsius: nil)
                == .keepCurrentMode
        )
        #expect(
            SMCHardwareSafetyPolicy.evaluateThermalWatchdog(fanMode: .presetSilent, hottestTemperatureCelsius: nil)
                == .failSafeRevertUnreadableSensors
        )
        #expect(
            SMCHardwareSafetyPolicy.evaluateThermalWatchdog(fanMode: .manual(ratio: 0.3), hottestTemperatureCelsius: .nan)
                == .failSafeRevertUnreadableSensors
        )
        #expect(
            SMCHardwareSafetyPolicy.evaluateThermalWatchdog(fanMode: .presetSilent, hottestTemperatureCelsius: 91.9)
                == .keepCurrentMode
        )
        #expect(
            SMCHardwareSafetyPolicy.evaluateThermalWatchdog(fanMode: .presetSilent, hottestTemperatureCelsius: 92.0)
                == .tripThermalFuse(temperatureCelsius: 92.0)
        )

        // Stateful controller check: engage manual fan mode at safe temperature, then break sensors.
        let backend = MockSMCHardwareBackend.appleSiliconWithFans(fanCount: 2, initialTempCelsius: 55.0)
        let controller = SMCHardwareController(backend: backend)

        let manualStatus = controller.handle(.setFanMode(.presetSilent))
        #expect(manualStatus.fanMode == .presetSilent)
        #expect(!manualStatus.thermalFuseTripped)
        #expect(backend.readRaw("F0Md", maxLength: 1) == [0x01])
        #expect(backend.readRaw("F1Md", maxLength: 1) == [0x01])

        // Sensors become unreadable (removed / returning nil).
        backend.mutate { state in
            state.numberValues.removeValue(forKey: "Tp01")
            state.numberValues.removeValue(forKey: "Tg08")
        }

        controller.runThermalAndHeartbeatWatchdog()
        let afterWatchdog = controller.currentStatus()
        #expect(afterWatchdog.fanMode == .auto)
        #expect(afterWatchdog.thermalFuseTripped)
        #expect(afterWatchdog.lastError?.lowercased().contains("unreadable") == true)
        #expect(backend.readRaw("F0Md", maxLength: 1) == [0x00])
        #expect(backend.readRaw("F1Md", maxLength: 1) == [0x00])
    }

    @Test("Thermal watchdog trips at >= 92 °C and heartbeat timeout restores Auto + requests idle exit")
    func testThermalFuseAndHeartbeatWatchdog() {
        let backend = MockSMCHardwareBackend.appleSiliconWithFans(fanCount: 1, initialTempCelsius: 60.0)
        let controller = SMCHardwareController(backend: backend)

        _ = controller.handle(.setFanMode(.presetCool))
        backend.mutate { $0.numberValues["Tp01"] = 92.5 }

        controller.runThermalAndHeartbeatWatchdog()
        let tripped = controller.currentStatus()
        #expect(tripped.fanMode == .auto)
        #expect(tripped.thermalFuseTripped)
        #expect(backend.readRaw("F0Md", maxLength: 1) == [0x00])

        // Re-engage manual mode and advance clock past heartbeat timeout (20s) and idle exit (30s).
        backend.mutate { $0.numberValues["Tp01"] = 50.0 }
        _ = controller.handle(.setFanMode(.presetSilent))
        backend.mutate { $0.currentDate = $0.currentDate.addingTimeInterval(25.0) }
        controller.runThermalAndHeartbeatWatchdog()
        #expect(controller.currentStatus().fanMode == .auto)
        #expect(backend.idleExitCount == 0)

        backend.mutate { $0.currentDate = $0.currentDate.addingTimeInterval(10.0) }
        controller.runThermalAndHeartbeatWatchdog()
        #expect(backend.idleExitCount == 1)
    }

    // MARK: - 5. CHWA-Only Mac Honest 80%-Only Reporting

    @Test("CHWA-only Macs report .fixed80PercentOnly capability and honest 80% vs 100% enforced mode")
    func testCHWAOnlyHonestReporting() {
        let backend = MockSMCHardwareBackend.appleSiliconWithFans(fanCount: 1) { state in
            state.keyInfos["CHWA"] = SMCKeyInfo(type: 0x75693820, size: 1, attributes: 0xd0)
            state.rawValues["CHWA"] = [0x00]
        }
        let controller = SMCHardwareController(backend: backend)

        let initial = controller.handle(.ping)
        #expect(initial.supportedChargeControl)
        #expect(initial.chargeControlCapability == .fixed80PercentOnly)
        #expect(initial.chargeMode == .systemDefault)
        #expect(initial.activeHardwareLimitPercent == 100)

        // Requesting 65% on a CHWA-only Mac writes CHWA=0x01 and honestly reports 80% (never 65%).
        let req65 = controller.handle(.setChargeMode(.chargeLimit(percent: 65)))
        #expect(backend.readRaw("CHWA", maxLength: 1) == [0x01])
        #expect(req65.chargeControlCapability == .fixed80PercentOnly)
        #expect(req65.chargeMode == .chargeLimit(percent: 80))
        #expect(req65.activeHardwareLimitPercent == 80)
        #expect(req65.lastError != nil)

        // Requesting exact 80% writes CHWA=0x01 with no error.
        let req80 = controller.handle(.setChargeMode(.chargeLimit(percent: 80)))
        #expect(backend.readRaw("CHWA", maxLength: 1) == [0x01])
        #expect(req80.chargeMode == .chargeLimit(percent: 80))
        #expect(req80.activeHardwareLimitPercent == 80)
        #expect(req80.lastError == nil)

        // Requesting forceDischarge on a CHWA-only Mac fails honestly without clobbering active 80% limit.
        let reqDischarge = controller.handle(.setChargeMode(.forceDischarge(targetPercent: 70)))
        #expect(backend.readRaw("CHWA", maxLength: 1) == [0x01])
        #expect(reqDischarge.chargeMode == .chargeLimit(percent: 80))
        #expect(reqDischarge.lastError != nil)

        // Requesting 90% on a CHWA-only Mac writes CHWA=0x00 and honestly reports .systemDefault / 100% (never 90%).
        let req90 = controller.handle(.setChargeMode(.chargeLimit(percent: 90)))
        #expect(backend.readRaw("CHWA", maxLength: 1) == [0x00])
        #expect(req90.chargeMode == .systemDefault)
        #expect(req90.activeHardwareLimitPercent == 100)
        #expect(req90.lastError != nil)

        // Requesting .systemDefault writes CHWA=0x00 cleanly with no error.
        let reqDefault = controller.handle(.setChargeMode(.systemDefault))
        #expect(backend.readRaw("CHWA", maxLength: 1) == [0x00])
        #expect(reqDefault.chargeMode == .systemDefault)
        #expect(reqDefault.activeHardwareLimitPercent == 100)
        #expect(reqDefault.lastError == nil)
    }

    @Test("HardwareControlService exposes .fixed80PercentOnly capability and honest effectiveChargeMode for CHWA-only helper")
    @MainActor
    func testHardwareControlServiceCHWAOnlyCapability() async {
        let controller = SMCDaemonController(
            status: { .enabled },
            register: {},
            unregister: {}
        )
        let transport = SMCHelperXPCTransport(send: { _ in
            SMCHelperStatus(
                isConnected: true,
                chargeMode: .chargeLimit(percent: 80),
                supportedChargeControl: true,
                fanCount: 1,
                activeHardwareLimitPercent: 80,
                chargeControlCapability: .fixed80PercentOnly
            )
        })
        let service = HardwareControlService(
            daemonController: controller,
            transport: transport,
            hardwareChargeLimitReader: { 80 },
            chargeControlSupportReader: { true },
            chargeControlCapabilityReader: { .fixed80PercentOnly }
        )

        _ = await service.refreshHelperStatus()
        #expect(service.supportsChargeControl)
        #expect(service.chargeControlCapability == .fixed80PercentOnly)
        #expect(service.effectiveChargeMode() == .chargeLimit(percent: 80))
    }

    // MARK: - 6. PeerCodeVerifier Fail-Closed Logic (Audit Token + SHA-256)

    @Test("SMCPeerVerifierPolicy fails closed on missing expected SHA-256 in release/signed builds and enforces exact 32-byte SHA-256 matching")
    func testPeerCodeVerifierFailClosedPolicy() {
        let validSHA256 = Data(repeating: 0xAB, count: 32)
        let otherSHA256 = Data(repeating: 0xCD, count: 32)
        let legacySHA1Length = Data(repeating: 0xAB, count: 20)

        let validPeer = SMCPeerSigningSnapshot(
            auditTokenPID: 4242,
            signingIdentifier: SMCHelperConstants.requiredClientIdentifier,
            meetsCodeValidityRequirement: true,
            leafCertificateSHA256: validSHA256
        )

        // 1. Release build with missing expected fingerprint ALWAYS fails closed, even if ad-hoc flag were true.
        let releaseMissingConfig = SMCPeerVerifierPolicy.makeDefaultConfig(
            selfLeafCertificateSHA256: nil,
            selfIsAdHocSigned: true,
            isDebugBuild: false
        )
        #expect(!releaseMissingConfig.allowMissingExpectedCertificateFingerprint)
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: validPeer, config: releaseMissingConfig)
                == .rejected(.missingExpectedCertificateFingerprint)
        )

        // 2. Debug build where self code inspection failed (not ad-hoc, no cert) ALSO fails closed.
        let debugInspectionFailedConfig = SMCPeerVerifierPolicy.makeDefaultConfig(
            selfLeafCertificateSHA256: nil,
            selfIsAdHocSigned: false,
            isDebugBuild: true
        )
        #expect(!debugInspectionFailedConfig.allowMissingExpectedCertificateFingerprint)
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: validPeer, config: debugInspectionFailedConfig)
                == .rejected(.missingExpectedCertificateFingerprint)
        )

        // 3. Explicit ad-hoc debug build allows missing fingerprint only when identifier & code validity pass.
        let debugAdHocConfig = SMCPeerVerifierPolicy.makeDefaultConfig(
            selfLeafCertificateSHA256: nil,
            selfIsAdHocSigned: true,
            isDebugBuild: true
        )
        #expect(debugAdHocConfig.allowMissingExpectedCertificateFingerprint)
        #expect(SMCPeerVerifierPolicy.evaluate(peer: validPeer, config: debugAdHocConfig) == .allowed)

        // 4. Signed build (release or debug) enforces exact 32-byte SHA-256 fingerprint match.
        let signedConfig = SMCPeerVerifierPolicy.makeDefaultConfig(
            selfLeafCertificateSHA256: validSHA256,
            selfIsAdHocSigned: false,
            isDebugBuild: false
        )
        #expect(SMCPeerVerifierPolicy.evaluate(peer: validPeer, config: signedConfig) == .allowed)

        let wrongCertPeer = SMCPeerSigningSnapshot(
            auditTokenPID: 4242,
            signingIdentifier: SMCHelperConstants.requiredClientIdentifier,
            meetsCodeValidityRequirement: true,
            leafCertificateSHA256: otherSHA256
        )
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: wrongCertPeer, config: signedConfig)
                == .rejected(.certificateFingerprintMismatch)
        )

        let missingPeerCert = SMCPeerSigningSnapshot(
            auditTokenPID: 4242,
            signingIdentifier: SMCHelperConstants.requiredClientIdentifier,
            meetsCodeValidityRequirement: true,
            leafCertificateSHA256: nil
        )
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: missingPeerCert, config: signedConfig)
                == .rejected(.missingPeerCertificateFingerprint)
        )

        // 5. Rejects malformed/legacy SHA-1 (20-byte) expected digest.
        let malformedExpectedConfig = SMCPeerVerificationConfig(
            expectedLeafCertificateSHA256: legacySHA1Length
        )
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: validPeer, config: malformedExpectedConfig)
                == .rejected(.invalidExpectedCertificateFingerprint)
        )

        // 6. Rejects invalid audit token PID, failed code validity, and wrong app identifier.
        let badPIDPeer = SMCPeerSigningSnapshot(
            auditTokenPID: 0,
            signingIdentifier: SMCHelperConstants.requiredClientIdentifier,
            meetsCodeValidityRequirement: true,
            leafCertificateSHA256: validSHA256
        )
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: badPIDPeer, config: signedConfig)
                == .rejected(.invalidAuditToken)
        )

        let invalidCodePeer = SMCPeerSigningSnapshot(
            auditTokenPID: 4242,
            signingIdentifier: SMCHelperConstants.requiredClientIdentifier,
            meetsCodeValidityRequirement: false,
            leafCertificateSHA256: validSHA256
        )
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: invalidCodePeer, config: signedConfig)
                == .rejected(.codeValidityFailed)
        )

        let wrongIdentifierPeer = SMCPeerSigningSnapshot(
            auditTokenPID: 4242,
            signingIdentifier: "com.evil.spoof",
            meetsCodeValidityRequirement: true,
            leafCertificateSHA256: validSHA256
        )
        #expect(
            SMCPeerVerifierPolicy.evaluate(peer: wrongIdentifierPeer, config: signedConfig)
                == .rejected(.identifierMismatch)
        )
    }

    @Test("PurahSMCHelper uses audit-token verification + SHA-256 and never racy PID or SHA-1")
    func testSMCHelperSourceUsesAuditTokenAndSHA256() throws {
        let helperMainURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahSMCHelper/main.swift")
        let source = try String(contentsOf: helperMainURL, encoding: .utf8)

        #expect(source.contains("xpc_connection_get_audit_token"))
        #expect(source.contains("kSecGuestAttributeAudit"))
        #expect(source.contains("SHA256.hash"))
        #expect(source.contains("import PurahSMCProtocol"))
        #expect(!source.contains("xpc_connection_get_pid"))
        #expect(!source.contains("kSecGuestAttributePid"))
        #expect(!source.contains("Insecure.SHA1"))
    }
}
