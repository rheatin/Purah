// Tests/PurahCoreTests/HardwareControlPhase2Tests.swift
import Testing
import Foundation
import os
import EventKit
@testable import PurahCore
@testable import PurahUI

@Suite("Hardware Control Phase 2 Tests", .serialized)
@MainActor
struct HardwareControlPhase2Tests {

    @Test("Live HardwareSMCReader reports non-nil GPU temperature and discovers real fans on Apple Silicon")
    func testLiveHardwareSMCReaderDiscovery() {
        let readings = HardwareSMCReader.thermalReadings()
        let gpu = readings.gpu
        #expect(gpu != nil, "Expected live dynamic SMC discovery to find a valid GPU sensor")
        if let gpu {
            #expect((1.0..<150.0).contains(gpu))
        }
        #expect(readings.fanCount == 2)
        if let minRPM = readings.fanMinRPM, let maxRPM = readings.fanMaxRPM {
            #expect(minRPM > 0)
            #expect(maxRPM > minRPM)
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
            lastError: nil
        )
        let statusData = try encoder.encode(status)
        let decodedStatus = try decoder.decode(SMCHelperStatus.self, from: statusData)
        #expect(decodedStatus == status)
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
        // Reaching limit inhibits charging
        let hitLimit = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .chargeLimit(percent: 80),
            batteryLevel: 80,
            currentlyInhibitingCharge: false
        )
        #expect(hitLimit.inhibitCharging == true)
        #expect(hitLimit.inhibitAdapter == false)
        #expect(hitLimit.nextMode == .chargeLimit(percent: 80))

        // Inside 3% deadband (78%) keeps inhibiting
        let inDeadband = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .chargeLimit(percent: 80),
            batteryLevel: 78,
            currentlyInhibitingCharge: true
        )
        #expect(inDeadband.inhibitCharging == true)

        // Dropping to limit - 3 (77%) re-enables charging
        let belowDeadband = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .chargeLimit(percent: 80),
            batteryLevel: 77,
            currentlyInhibitingCharge: true
        )
        #expect(belowDeadband.inhibitCharging == false)

        // Force discharge above target inhibits adapter
        let discharging = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .forceDischarge(targetPercent: 80),
            batteryLevel: 88,
            currentlyInhibitingCharge: false
        )
        #expect(discharging.inhibitAdapter == true)
        #expect(discharging.inhibitCharging == true)
        #expect(discharging.nextMode == .forceDischarge(targetPercent: 80))

        // Reaching target clears adapter inhibit and transitions to chargeLimit
        let reachedTarget = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .forceDischarge(targetPercent: 80),
            batteryLevel: 80,
            currentlyInhibitingCharge: true
        )
        #expect(reachedTarget.inhibitAdapter == false)
        #expect(reachedTarget.inhibitCharging == true)
        #expect(reachedTarget.nextMode == .chargeLimit(percent: 80))

        // Force discharge below 20% floor clamps to 20% and stops discharging immediately
        let floorGuard = SMCHardwareSafetyPolicy.evaluateChargeControl(
            mode: .forceDischarge(targetPercent: 10),
            batteryLevel: 20,
            currentlyInhibitingCharge: true
        )
        #expect(floorGuard.inhibitAdapter == false)
        #expect(floorGuard.nextMode == .chargeLimit(percent: 20))

        // System default clears all inhibits and restores 100% firmware limit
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

        let service = HardwareControlService(daemonController: controller, transport: transport)
        #expect(service.accessStatus == .notDetermined)

        // First registration requiring approval transitions to .denied and opens Login Items
        let afterRegister = await service.requestEnableHelper()
        #expect(afterRegister == .denied)
        #expect(openedLoginItems.withLock { $0 } == 1)

        // Once user approves in System Settings -> .enabled -> .authorized
        regState.withLock { $0 = .enabled }
        #expect(service.refreshRegistrationStatus() == .authorized)

        let chargeReply = await service.setChargeMode(.chargeLimit(percent: 80))
        #expect(chargeReply.isConnected)
        #expect(chargeReply.chargeMode == .chargeLimit(percent: 80))

        let fanReply = await service.setFanMode(.presetCool)
        #expect(fanReply.fanMode == .presetCool)

        // Uninstalling restores all defaults before disconnecting and unregistering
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
        #expect(PluginPermission.hardwareControl.privacySettingsAnchor == "LoginItems")

        // Onboarding promptable() must never include .hardwareControl
        let promptablePermissions = PermissionInventory.promptable().map(\.permission)
        #expect(!promptablePermissions.contains(.hardwareControl))

        // Explicit requestAccess invokes the hardware requester
        let granted = await manager.requestAccess(for: .hardwareControl)
        #expect(granted)
        #expect(hwPromptCount.withLock { $0 } == 1)
        #expect(manager.status(for: .hardwareControl) == .authorized)

        // Capability enforcement succeeds when declared & authorized, fails when undeclared
        #expect(throws: Never.self) {
            try manager.enforceCapability(pluginId: "vitals", permission: .hardwareControl, declaredIn: [.machTelemetry, .hardwareControl])
        }
        #expect(throws: PurahCapabilityError.permissionNotDeclared(pluginId: "other", permission: .hardwareControl)) {
            try manager.enforceCapability(pluginId: "other", permission: .hardwareControl, declaredIn: [.machTelemetry])
        }

        // Denied/notDetermined fails enforceCapability with permissionNotAuthorized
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

        // 1. Plugin WITHOUT .hardwareControl declared -> blocked even if helper is authorized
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

        // 2. Plugin WITH .hardwareControl declared, helper NOT authorized -> blocked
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

        // 3. Plugin WITH .hardwareControl declared AND authorized -> dispatched!
        hwAuthorized.withLock { $0 = true }
        loader.hardwareControlPermissionManager.refreshStatuses()

        loader.handleExternalPluginAction(pluginId: declaredId, action: "setHardwareControl", payload: payload)
        try? await Task.sleep(for: .milliseconds(25))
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
}
