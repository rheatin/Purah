import Testing
import Foundation
import AppKit
import SwiftUI
import os
import EventKit
@testable import PurahCore
@testable import PurahUI

@Suite("Hardware Control Phase 2 Tests", .serialized)
@MainActor
struct HardwareControlPhase2Tests {

    @Test("Live HardwareSMCReader reports valid GPU temperature and fans when bare-metal SMC hardware exists")
    func testLiveHardwareSMCReaderDiscovery() {
        let readings = HardwareSMCReader.thermalReadings()
        let gpu = readings.gpu
        if !HardwareSMCReader.isRunningInVirtualMachine && HardwareSMCReader.hasLiveSMCHardware {
            #expect(gpu != nil, "Expected live dynamic SMC discovery to find a valid GPU sensor on bare-metal hardware")
        }
        if let gpu {
            #expect((1.0..<150.0).contains(gpu))
        }
        if let cpu = readings.cpu {
            #expect((1.0..<150.0).contains(cpu))
        }
        #expect((0...8).contains(readings.fanCount))
        if readings.fanCount > 0 {
            #expect(readings.fanMinRPM != nil)
            #expect(readings.fanMaxRPM != nil)
            if let minRPM = readings.fanMinRPM, let maxRPM = readings.fanMaxRPM {
                #expect(minRPM >= 0)
                #expect(maxRPM > 0)
                #expect(maxRPM > minRPM)
            }
            if let fanRPM = readings.fanRPM {
                #expect(fanRPM >= 0)
            }
        }
    }

    @Test("SMCHelperCommand and SMCHelperStatus round-trip cleanly across all charge and fan modes")
    func testWireModelsCodableRoundTrip() throws {
        let commands: [SMCHelperCommand] = [
            .ping,
            .setChargeMode(.systemDefault),
            .setChargeMode(.chargeLimit(percent: 80)),
            .setChargeMode(.forceDischarge(targetPercent: 75)),
            .setFanMode(.auto),
            .setFanMode(.presetSilent),
            .setFanMode(.presetCool),
            .setFanMode(.presetMax),
            .setFanMode(.manual(ratio: 0.55)),
            .restoreAllDefaults
        ]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for command in commands {
            let data = try encoder.encode(command)
            let decoded = try decoder.decode(SMCHelperCommand.self, from: data)
            #expect(decoded == command)
        }

        let status = SMCHelperStatus(
            isConnected: true,
            chargeMode: .chargeLimit(percent: 80),
            fanMode: .presetCool,
            thermalFuseTripped: false,
            supportedChargeControl: true,
            fanCount: 2,
            lastError: nil,
            activeHardwareLimitPercent: 80
        )
        let statusData = try encoder.encode(status)
        let decodedStatus = try decoder.decode(SMCHelperStatus.self, from: statusData)
        #expect(decodedStatus == status)
        #expect(decodedStatus.activeHardwareLimitPercent == 80)
    }

    @Test("HardwareSMCReader decodes M5 Pro CHLT, little-endian B0UC, BMSC, CHLS, BCLM, and CHWA charge limits")
    func testDecodeChargeLimitPercent() {
        // M5 Pro Mac17,8 CHLT: 3 bytes [limit, hyst1, hyst2]
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHLT", bytes: [0x50, 0x05, 0x05]) == 80)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHLT", bytes: [0x64, 0x05, 0x05]) == 100)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHLT", bytes: [0x00, 0x05, 0x05]) == nil)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHLT", bytes: []) == nil)

        // Apple Silicon little-endian ui16 B0UC
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "B0UC", bytes: [0x50, 0x00]) == 80)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "B0UC", bytes: [0x00, 0x50]) == nil)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "B0UC", bytes: [0x50]) == nil)

        // Single/first-byte keys: BMSC, CHLS, BCLM
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "BMSC", bytes: [0x50]) == 80)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHLS", bytes: [0x5A]) == 90)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "BCLM", bytes: [0x4B]) == 75)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "BCLM", bytes: [0x65]) == nil)

        // M1-M3 CHWA fixed 80% boolean flag
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHWA", bytes: [0x01]) == 80)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHWA", bytes: [0x00]) == 100)
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "CHWA", bytes: [0x02]) == nil)

        // Unknown key
        #expect(HardwareSMCReader.decodeChargeLimitPercent(key: "XXXX", bytes: [0x50]) == nil)
    }

    @Test("HardwareControlService.effectiveChargeMode reflects active hardware 80% limit before helper connection")
    func testEffectiveChargeModeReflectsHardwareLimitBeforeHelperConnection() async {
        let disconnectedController = SMCDaemonController(
            status: { .notRegistered },
            register: {},
            unregister: {}
        )
        let nullTransport = SMCHelperXPCTransport(send: { _ in nil })

        // Unprivileged SMC reader reports 80% (e.g., macOS native 80% limit on M5 Pro)
        let withHardware80 = HardwareControlService(
            daemonController: disconnectedController,
            transport: nullTransport,
            hardwareChargeLimitReader: { 80 },
            chargeControlSupportReader: { true }
        )
        #expect(!withHardware80.status.isConnected)
        #expect(withHardware80.effectiveChargeMode() == .chargeLimit(percent: 80))

        // Unprivileged SMC reader reports 100% -> .systemDefault
        let withHardware100 = HardwareControlService(
            daemonController: disconnectedController,
            transport: nullTransport,
            hardwareChargeLimitReader: { 100 },
            chargeControlSupportReader: { true }
        )
        #expect(withHardware100.effectiveChargeMode() == .systemDefault)

        // Fallback hardware limit from HardwareVitalsInfo takes precedence over reader when helper disconnected
        let withFallback = HardwareControlService(
            daemonController: disconnectedController,
            transport: nullTransport,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { true }
        )
        #expect(withFallback.effectiveChargeMode() == .systemDefault)
        #expect(withFallback.effectiveChargeMode(fallbackHardwareLimit: 80) == .chargeLimit(percent: 80))
        #expect(withFallback.effectiveChargeMode(fallbackHardwareLimit: 85) == .chargeLimit(percent: 85))
        #expect(withFallback.effectiveChargeMode(fallbackHardwareLimit: 100) == .systemDefault)

        // Connected helper reporting activeHardwareLimitPercent = 80 and custom mode
        let enabledController = SMCDaemonController(
            status: { .enabled },
            register: {},
            unregister: {}
        )
        let helperTransport = SMCHelperXPCTransport(send: { command in
            switch command {
            case .ping:
                return SMCHelperStatus(
                    isConnected: true,
                    chargeMode: .chargeLimit(percent: 80),
                    supportedChargeControl: true,
                    fanCount: 2,
                    activeHardwareLimitPercent: 80
                )
            case .setChargeMode(let mode):
                return SMCHelperStatus(
                    isConnected: true,
                    chargeMode: mode,
                    supportedChargeControl: true,
                    fanCount: 2,
                    activeHardwareLimitPercent: mode == .systemDefault ? 100 : 90
                )
            default:
                return SMCHelperStatus(isConnected: true, supportedChargeControl: true, fanCount: 2)
            }
        })
        let connected = HardwareControlService(
            daemonController: enabledController,
            transport: helperTransport,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { true }
        )
        _ = await connected.refreshHelperStatus()
        #expect(connected.status.isConnected)
        #expect(connected.status.activeHardwareLimitPercent == 80)
        #expect(connected.effectiveChargeMode() == .chargeLimit(percent: 80))

        _ = await connected.setChargeMode(.chargeLimit(percent: 90))
        #expect(connected.effectiveChargeMode() == .chargeLimit(percent: 90))

        _ = await connected.setChargeMode(.systemDefault)
        #expect(connected.effectiveChargeMode() == .systemDefault)
    }

    @Test("HardwareSMCReader.isKeyWritable gates on SMC_KEY_ATTR_WRITE (0x40) and HardwareControlService.supportsChargeControl requires both local writable keys and helper support")
    func testSMCWriteAttributeGatingAndSupportsChargeControl() async {
        // Read-only keys (e.g., M5 Pro Mac17,8 CHLT/B0UC attr=0x94, standard read-only 0x84)
        #expect(!HardwareSMCReader.isKeyWritable(attributes: 0x94))
        #expect(!HardwareSMCReader.isKeyWritable(attributes: 0x84))
        #expect(!HardwareSMCReader.isKeyWritable(attributes: 0x00))

        // Writable keys (e.g., fan control / older Apple Silicon charge keys with bit 0x40 set)
        #expect(HardwareSMCReader.isKeyWritable(attributes: 0xd0))
        #expect(HardwareSMCReader.isKeyWritable(attributes: 0xd4))
        #expect(HardwareSMCReader.isKeyWritable(attributes: 0x40))

        let disconnectedController = SMCDaemonController(
            status: { .notRegistered },
            register: {},
            unregister: {}
        )
        let nullTransport = SMCHelperXPCTransport(send: { _ in nil })

        let unsupportedDisconnected = HardwareControlService(
            daemonController: disconnectedController,
            transport: nullTransport,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { false }
        )
        #expect(!unsupportedDisconnected.status.isConnected)
        #expect(!unsupportedDisconnected.supportsChargeControl)

        let supportedDisconnected = HardwareControlService(
            daemonController: disconnectedController,
            transport: nullTransport,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { true }
        )
        #expect(!supportedDisconnected.status.isConnected)
        #expect(supportedDisconnected.supportsChargeControl)

        let enabledController = SMCDaemonController(
            status: { .enabled },
            register: {},
            unregister: {}
        )
        let helperReportsUnsupported = SMCHelperXPCTransport(send: { _ in
            SMCHelperStatus(isConnected: true, supportedChargeControl: false, fanCount: 2)
        })
        let connectedUnsupported = HardwareControlService(
            daemonController: enabledController,
            transport: helperReportsUnsupported,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { true }
        )
        _ = await connectedUnsupported.refreshHelperStatus()
        #expect(connectedUnsupported.status.isConnected)
        #expect(!connectedUnsupported.supportsChargeControl)

        let helperReportsSupported = SMCHelperXPCTransport(send: { _ in
            SMCHelperStatus(isConnected: true, supportedChargeControl: true, fanCount: 2)
        })
        // When both local key-attribute probe and helper report support, supportsChargeControl is true.
        let connectedBothSupported = HardwareControlService(
            daemonController: enabledController,
            transport: helperReportsSupported,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { true }
        )
        _ = await connectedBothSupported.refreshHelperStatus()
        #expect(connectedBothSupported.status.isConnected)
        #expect(connectedBothSupported.supportsChargeControl)

        // When local key-attribute probe reports zero writable keys, supportsChargeControl stays false
        // even if a pre-upgrade resident helper still reports supportedChargeControl == true.
        let connectedLegacyHelper = HardwareControlService(
            daemonController: enabledController,
            transport: helperReportsSupported,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { false }
        )
        _ = await connectedLegacyHelper.refreshHelperStatus()
        #expect(connectedLegacyHelper.status.isConnected)
        #expect(!connectedLegacyHelper.supportsChargeControl)
    }

    @Test("HardwareControlService disarms active charge limit on pre-upgrade helper once and clears stale charge-limit errors when unsupported")
    func testUnsupportedHardwareDisarmsLegacyHelperChargeModeOnceAndClearsChargeError() async {
        let enabledController = SMCDaemonController(
            status: { .enabled },
            register: {},
            unregister: {}
        )
        let receivedCommands = OSAllocatedUnfairLock(initialState: [SMCHelperCommand]())
        let activeChargeMode = OSAllocatedUnfairLock(initialState: SMCChargeControlMode.chargeLimit(percent: 70))

        let legacyHelperTransport = SMCHelperXPCTransport(send: { command in
            receivedCommands.withLock { $0.append(command) }
            switch command {
            case .ping:
                let mode = activeChargeMode.withLock { $0 }
                return SMCHelperStatus(
                    isConnected: true,
                    chargeMode: mode,
                    fanMode: .auto,
                    supportedChargeControl: true,
                    fanCount: 2,
                    lastError: mode == .systemDefault ? nil : "SMC rejected charge-limit write (CHLT)."
                )
            case .setChargeMode(let mode):
                activeChargeMode.withLock { $0 = mode }
                // Simulate pre-upgrade helper failing writeFirmwareChargeLimit(100) on read-only CHLT while resetting mode.
                return SMCHelperStatus(
                    isConnected: true,
                    chargeMode: mode,
                    fanMode: .auto,
                    supportedChargeControl: true,
                    fanCount: 2,
                    lastError: "SMC rejected charge-limit write (CHLT)."
                )
            case .setFanMode(let fanMode):
                return SMCHelperStatus(
                    isConnected: true,
                    chargeMode: activeChargeMode.withLock { $0 },
                    fanMode: fanMode,
                    supportedChargeControl: true,
                    fanCount: 2,
                    lastError: "SMC rejected fan write (F0Tg)."
                )
            case .restoreAllDefaults:
                activeChargeMode.withLock { $0 = .systemDefault }
                return SMCHelperStatus(isConnected: true, supportedChargeControl: true, fanCount: 2)
            }
        })

        let service = HardwareControlService(
            daemonController: enabledController,
            transport: legacyHelperTransport,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { false }
        )

        let reply = await service.refreshHelperStatus()
        #expect(reply.isConnected)
        #expect(!service.supportsChargeControl)
        #expect(reply.chargeMode == .systemDefault)
        #expect(reply.lastError == nil)
        #expect(service.status.lastError == nil)

        // Subsequent ping should not re-dispatch .setChargeMode(.systemDefault) even if hardware reports a non-default limit.
        activeChargeMode.withLock { $0 = .chargeLimit(percent: 80) }
        _ = await service.refreshHelperStatus()
        let disarmCalls = receivedCommands.withLock { cmds in
            cmds.filter { $0 == .setChargeMode(.systemDefault) }
        }
        #expect(disarmCalls.count == 1)
        #expect(service.status.lastError == nil)

        // Fan-specific errors must still be preserved even when charge control is unsupported.
        let fanReply = await service.setFanMode(.presetMax)
        #expect(fanReply.lastError == "SMC rejected fan write (F0Tg).")
    }

    @Test("Thermal fuse trips at >= 92°C and fan target RPM clamps within hardware min/max bounds")
    func testThermalFuseAndFanTargetPolicy() {
        #expect(!SMCHardwareSafetyPolicy.shouldTripThermalFuse(hottestTemperatureCelsius: nil))
        #expect(!SMCHardwareSafetyPolicy.shouldTripThermalFuse(hottestTemperatureCelsius: .nan))
        #expect(!SMCHardwareSafetyPolicy.shouldTripThermalFuse(hottestTemperatureCelsius: 91.9))
        #expect(SMCHardwareSafetyPolicy.shouldTripThermalFuse(hottestTemperatureCelsius: 92.0))
        #expect(SMCHardwareSafetyPolicy.shouldTripThermalFuse(hottestTemperatureCelsius: 98.4))

        #expect(SMCHardwareSafetyPolicy.targetRPM(for: .auto, minRPM: 1350, maxRPM: 5350) == nil)
        #expect(SMCHardwareSafetyPolicy.targetRPM(for: .presetSilent, minRPM: 1350, maxRPM: 5350) == 2150)
        #expect(SMCHardwareSafetyPolicy.targetRPM(for: .presetCool, minRPM: 1350, maxRPM: 5350) == 3950)
        #expect(SMCHardwareSafetyPolicy.targetRPM(for: .presetMax, minRPM: 1350, maxRPM: 5350) == 5350)
        #expect(SMCHardwareSafetyPolicy.targetRPM(for: .manual(ratio: 1.5), minRPM: 1350, maxRPM: 5350) == 5350)
        #expect(SMCHardwareSafetyPolicy.targetRPM(for: .manual(ratio: -0.2), minRPM: 1350, maxRPM: 5350) == 1350)
    }

    @Test("Charge hysteresis inhibits at >= limit, allows at <= limit - 3, and enforces 20% force-discharge floor")
    func testChargeHysteresisAndDischargeFloor() {
        let hitLimit = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .chargeLimit(percent: 80),
            batteryLevel: 80,
            currentlyInhibitingCharge: false
        )
        #expect(hitLimit.inhibitCharging == true)
        #expect(hitLimit.inhibitAdapter == false)
        #expect(hitLimit.nextMode == .chargeLimit(percent: 80))

        let inDeadband = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .chargeLimit(percent: 80),
            batteryLevel: 78,
            currentlyInhibitingCharge: true
        )
        #expect(inDeadband.inhibitCharging == true)

        let belowDeadband = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .chargeLimit(percent: 80),
            batteryLevel: 77,
            currentlyInhibitingCharge: true
        )
        #expect(belowDeadband.inhibitCharging == false)

        let discharging = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .forceDischarge(targetPercent: 80),
            batteryLevel: 88,
            currentlyInhibitingCharge: false
        )
        #expect(discharging.inhibitAdapter == true)
        #expect(discharging.inhibitCharging == true)
        #expect(discharging.nextMode == .forceDischarge(targetPercent: 80))

        let reachedTarget = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .forceDischarge(targetPercent: 80),
            batteryLevel: 80,
            currentlyInhibitingCharge: true
        )
        #expect(reachedTarget.inhibitAdapter == false)
        #expect(reachedTarget.inhibitCharging == true)
        #expect(reachedTarget.nextMode == .chargeLimit(percent: 80))

        let floorGuard = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .forceDischarge(targetPercent: 10),
            batteryLevel: 20,
            currentlyInhibitingCharge: true
        )
        #expect(floorGuard.inhibitAdapter == false)
        #expect(floorGuard.nextMode == .chargeLimit(percent: 20))

        let defaults = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .systemDefault,
            batteryLevel: 95,
            currentlyInhibitingCharge: true
        )
        #expect(!defaults.inhibitCharging)
        #expect(!defaults.inhibitAdapter)
        #expect(defaults.firmwareLimitPercent == 100)
    }

    @Test("HardwareControlService maps SMAppService states, dispatches commands, and restores defaults on uninstall")
    func testHardwareControlServiceStateMachine() async {
        let regState = OSAllocatedUnfairLock(initialState: SMCDaemonRegistrationStatus.notRegistered)
        let openedLoginItems = OSAllocatedUnfairLock(initialState: 0)
        let receivedCommands = OSAllocatedUnfairLock(initialState: [SMCHelperCommand]())
        let disconnected = OSAllocatedUnfairLock(initialState: 0)

        let controller = SMCDaemonController(
            status: { regState.withLock { $0 } },
            register: {
                regState.withLock { $0 = .requiresApproval }
            },
            unregister: {
                regState.withLock { $0 = .notRegistered }
            },
            openLoginItemsSettings: {
                openedLoginItems.withLock { $0 += 1 }
            }
        )

        let transport = SMCHelperXPCTransport(
            send: { command in
                receivedCommands.withLock { $0.append(command) }
                switch command {
                case .ping:
                    return SMCHelperStatus(isConnected: true, supportedChargeControl: true, fanCount: 2)
                case .setChargeMode(let mode):
                    return SMCHelperStatus(isConnected: true, chargeMode: mode, supportedChargeControl: true, fanCount: 2)
                case .setFanMode(let mode):
                    return SMCHelperStatus(isConnected: true, fanMode: mode, supportedChargeControl: true, fanCount: 2)
                case .restoreAllDefaults:
                    return SMCHelperStatus(isConnected: true, chargeMode: .systemDefault, fanMode: .auto, supportedChargeControl: true, fanCount: 2)
                }
            },
            disconnect: {
                disconnected.withLock { $0 += 1 }
            }
        )

        let service = HardwareControlService(
            daemonController: controller,
            transport: transport,
            hardwareChargeLimitReader: { nil },
            chargeControlSupportReader: { true }
        )
        #expect(service.accessStatus == .notDetermined)

        let afterRegister = await service.requestEnableHelper()
        #expect(afterRegister == .requiresApproval)
        #expect(service.accessStatus == .requiresApproval)
        #expect(!afterRegister.isGranted)
        #expect(openedLoginItems.withLock { $0 } == 1)

        // Calling requestEnableHelper while awaiting Login Items approval re-opens Login Items and preserves .requiresApproval.
        let whilePending = await service.requestEnableHelper()
        #expect(whilePending == .requiresApproval)
        #expect(openedLoginItems.withLock { $0 } == 2)

        regState.withLock { $0 = .enabled }
        #expect(service.refreshRegistrationStatus() == .authorized)

        let chargeReply = await service.setChargeMode(.chargeLimit(percent: 80))
        #expect(chargeReply.isConnected)
        #expect(chargeReply.chargeMode == .chargeLimit(percent: 80))

        let fanReply = await service.setFanMode(.presetCool)
        #expect(fanReply.fanMode == .presetCool)

        let uninstalled = await service.uninstallHelper()
        #expect(uninstalled)
        #expect(service.accessStatus == .notDetermined)
        #expect(service.status.chargeMode == .systemDefault)
        #expect(service.status.fanMode == .auto)
        #expect(disconnected.withLock { $0 } == 1)
        let cmds = receivedCommands.withLock { $0 }
        #expect(cmds.contains(.setChargeMode(.chargeLimit(percent: 80))))
        #expect(cmds.contains(.setFanMode(.presetCool)))
        #expect(cmds.last == .restoreAllDefaults)
    }

    @Test("PermissionManager handles .hardwareControl exhaustively and excludes it from Onboarding and guaranteeAllAccess")
    func testPermissionManagerHardwareControlIsolation() async {
        let hwPromptCount = OSAllocatedUnfairLock(initialState: 0)
        let hwStatus = OSAllocatedUnfairLock(initialState: AccessStatus.notDetermined)

        let manager = PermissionManager(
            notificationCenter: NotificationCenter(),
            calendarAuthorizationReader: { .denied },
            remindersAuthorizationReader: { .denied },
            hardwareControlStatusReader: { hwStatus.withLock { $0 } },
            hardwareControlRequester: {
                hwPromptCount.withLock { $0 += 1 }
                hwStatus.withLock { $0 = .authorized }
                return true
            }
        )

        #expect(manager.status(for: .hardwareControl) == .notDetermined)
        #expect(PluginPermission.hardwareControl.isTCCRestricted)
        #expect(PluginPermission.hardwareControl.isBackgroundHelperService)
        #expect(!PluginPermission.calendar.isBackgroundHelperService)
        #expect(PluginPermission.hardwareControl.privacySettingsAnchor == "LoginItems")
        #expect(SMCDaemonRegistrationStatus.requiresApproval.accessStatus == .requiresApproval)
        #expect(!AccessStatus.requiresApproval.isGranted)

        let promptablePermissions = PermissionInventory.promptable().map(\.permission)
        #expect(!promptablePermissions.contains(.hardwareControl))

        let granted = await manager.requestAccess(for: .hardwareControl)
        #expect(granted)
        #expect(hwPromptCount.withLock { $0 } == 1)
        #expect(manager.status(for: .hardwareControl) == .authorized)

        #expect(throws: Never.self) {
            try manager.enforceCapability(pluginId: "vitals", permission: .hardwareControl, declaredIn: [.machTelemetry, .hardwareControl])
        }
        #expect(throws: PurahCapabilityError.permissionNotDeclared(pluginId: "other", permission: .hardwareControl)) {
            try manager.enforceCapability(pluginId: "other", permission: .hardwareControl, declaredIn: [.machTelemetry])
        }

        hwStatus.withLock { $0 = .requiresApproval }
        manager.refreshStatuses()
        #expect(manager.status(for: .hardwareControl) == .requiresApproval)
        #expect(throws: PurahCapabilityError.permissionNotAuthorized(pluginId: "vitals", permission: .hardwareControl)) {
            try manager.enforceCapability(pluginId: "vitals", permission: .hardwareControl, declaredIn: [.hardwareControl])
        }

        hwStatus.withLock { $0 = .denied }
        manager.refreshStatuses()
        #expect(throws: PurahCapabilityError.permissionNotAuthorized(pluginId: "vitals", permission: .hardwareControl)) {
            try manager.enforceCapability(pluginId: "vitals", permission: .hardwareControl, declaredIn: [.hardwareControl])
        }
    }

    @Test("C-ABI setHardwareControl enforces .hardwareControl capability before dispatching")
    func testABISetHardwareControlCapabilityEnforcement() async throws {
        let suite = TestDefaults.uniqueName("abi_hardware_control")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let loader = PluginDynamicLoader(userDefaults: defaults)
        let hwAuthorized = OSAllocatedUnfairLock(initialState: false)
        let dispatched = OSAllocatedUnfairLock(initialState: [PurahABIHardwareControlRequest]())

        loader.hardwareControlPermissionManager = PermissionManager(
            notificationCenter: NotificationCenter(),
            calendarAuthorizationReader: { .denied },
            remindersAuthorizationReader: { .denied },
            hardwareControlStatusReader: { hwAuthorized.withLock { $0 } ? .authorized : .notDetermined },
            hardwareControlRequester: { false }
        )
        loader.hardwareControlHandler = { req in
            dispatched.withLock { $0.append(req) }
        }

        let payload = try #require(
            String(
                data: JSONEncoder().encode(
                    PurahABIHardwareControlRequest(
                        chargeMode: .chargeLimit(percent: 80),
                        fanMode: .presetSilent
                    )
                ),
                encoding: .utf8
            )
        )

        hwAuthorized.withLock { $0 = true }
        loader.hardwareControlPermissionManager.refreshStatuses()

        let undeclaredId = "com.test.hw.undeclared.\(UUID().uuidString.prefix(8))"
        let undeclaredManifest = PurahPluginManifest(
            id: undeclaredId,
            displayName: "NoHW",
            systemIcon: "cpu",
            description: "No hardwareControl",
            defaultEdge: .left,
            preferredZone: .glance,
            defaultColorHex: "#00E5A3",
            permissions: [.machTelemetry]
        )
        let undeclaredPlugin = DynamicABIPodPlugin(manifest: undeclaredManifest)
        store.pods.append(undeclaredManifest.makeDefaultSlotPod(isEnabled: true))
        PluginRegistry.shared.register(undeclaredPlugin, store: store)
        loader.registerStore(store, for: undeclaredId)
        loader.markLoadedForTesting(id: undeclaredId)
        defer {
            loader.unmarkLoadedForTesting(id: undeclaredId)
            PluginRegistry.shared.unregister(id: undeclaredId, store: store)
        }

        loader.handleExternalPluginAction(pluginId: undeclaredId, action: "setHardwareControl", payload: payload)
        await Task.yield()
        #expect(dispatched.withLock { $0 }.isEmpty)

        hwAuthorized.withLock { $0 = false }
        loader.hardwareControlPermissionManager.refreshStatuses()

        let declaredId = "com.test.hw.declared.\(UUID().uuidString.prefix(8))"
        let declaredManifest = PurahPluginManifest(
            id: declaredId,
            displayName: "WithHW",
            systemIcon: "fanblades.fill",
            description: "Declares hardwareControl",
            defaultEdge: .left,
            preferredZone: .glance,
            defaultColorHex: "#00E5A3",
            permissions: [.hardwareControl]
        )
        let declaredPlugin = DynamicABIPodPlugin(manifest: declaredManifest)
        store.pods.append(declaredManifest.makeDefaultSlotPod(isEnabled: true))
        PluginRegistry.shared.register(declaredPlugin, store: store)
        loader.registerStore(store, for: declaredId)
        loader.markLoadedForTesting(id: declaredId)
        defer {
            loader.unmarkLoadedForTesting(id: declaredId)
            PluginRegistry.shared.unregister(id: declaredId, store: store)
        }

        loader.handleExternalPluginAction(pluginId: declaredId, action: "setHardwareControl", payload: payload)
        await Task.yield()
        #expect(dispatched.withLock { $0 }.isEmpty)

        hwAuthorized.withLock { $0 = true }
        loader.hardwareControlPermissionManager.refreshStatuses()

        loader.handleExternalPluginAction(pluginId: declaredId, action: "setHardwareControl", payload: payload)
        for _ in 0..<50 where dispatched.withLock({ $0.isEmpty }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let received = dispatched.withLock { $0 }
        #expect(received.count == 1)
        #expect(received.first?.chargeMode == .chargeLimit(percent: 80))
        #expect(received.first?.fanMode == .presetSilent)
    }

    @Test("VitalsPowerTab powerFlowNaturalHeight tightens when INPUT footer is absent")
    func testPowerFlowDynamicHeight() {
        let acNoSystemWatts = HardwareVitalsInfo(
            powerSource: "AC Power",
            powerSystemWatts: 0,
            powerAdapterWatts: 140
        )
        let acWithSystemWatts = HardwareVitalsInfo(
            powerSource: "AC Power",
            powerSystemWatts: 22.5,
            powerAdapterWatts: 140
        )
        let onBattery = HardwareVitalsInfo(
            powerSource: "Battery",
            powerSystemWatts: 0
        )

        #expect(HardwareVitalsDrawerView.powerFlowNaturalHeight(for: acNoSystemWatts) == 82)
        #expect(HardwareVitalsDrawerView.powerFlowNaturalHeight(for: acWithSystemWatts) == 98)
        #expect(HardwareVitalsDrawerView.powerFlowNaturalHeight(for: onBattery) == 98)
    }

    @Test("SystemAccessSettingsView renders cleanly with Grant All status card and background service section")
    func testSystemAccessSettingsViewRenders() throws {
        let suite = TestDefaults.uniqueName("system_access_settings_render")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let view = SystemAccessSettingsView(store: store)
        let hosting = NSHostingView(rootView: view)
        let size = CGSize(width: 680, height: 600)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0)
        #expect(bitmap.pixelsHigh > 0)
    }

    @Test("PurahSMCHelper never mixes @MainActor or MainActor.assumeIsolated with dispatchMain()")
    func testSMCHelperAvoidsMainActorWithDispatchMain() throws {
        let helperMainURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahSMCHelper/main.swift")
        let source = try String(contentsOf: helperMainURL, encoding: .utf8)

        // On Darwin, dispatchMain() calls pthread_exit on Thread 0 and executes
        // _dispatch_main_q on kevent worker threads (pthread_main_np() == 0),
        // causing Swift 6's MainActor.assumeIsolated to SIGTRAP immediately.
        #expect(source.contains("dispatchMain()"))
        #expect(!source.contains("MainActor.assumeIsolated"), "PurahSMCHelper must never call MainActor.assumeIsolated under dispatchMain()")
        #expect(!source.contains("@MainActor"), "PurahSMCHelper must isolate state on a dedicated serial DispatchQueue rather than @MainActor")
        #expect(!source.contains("DispatchQueue.main"), "PurahSMCHelper should schedule all sources/XPC peers on its dedicated serial daemonQueue")
    }
}
