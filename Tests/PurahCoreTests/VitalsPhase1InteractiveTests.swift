import AppKit
import Foundation
import os
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Vitals Phase 1 Core Interactive Services", .serialized)
@MainActor
struct VitalsPhase1CoreTests {

    private final class MockAssertionTracker: Sendable {
        struct State: Sendable {
            var nextID: UInt32 = 100
            var acquired: [UInt32] = []
            var released: [UInt32] = []
            var shouldFailAcquire = false
        }

        let lock = OSAllocatedUnfairLock(initialState: State())

        var driver: VitalsKeepAwakeService.AssertionDriver {
            VitalsKeepAwakeService.AssertionDriver(
                acquire: { [self] _ in
                    lock.withLock { state in
                        guard !state.shouldFailAcquire else { return nil }
                        let id = state.nextID
                        state.nextID += 1
                        state.acquired.append(id)
                        return id
                    }
                },
                release: { [self] id in
                    lock.withLock { state in
                        state.released.append(id)
                    }
                }
            )
        }

        var acquired: [UInt32] { lock.withLock(\.acquired) }
        var released: [UInt32] { lock.withLock(\.released) }
    }

    @Test("Keep Awake state machine transitions off -> timed -> indefinite -> off with balanced acquire/release")
    func testKeepAwakeStateMachineAndAssertionBalance() {
        let tracker = MockAssertionTracker()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let service = VitalsKeepAwakeService(
            driver: tracker.driver,
            now: { fixedNow },
            sleep: { _ in
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
        )
        defer { service.shutdown() }

        #expect(service.mode == .off)
        #expect(!service.isActive)
        #expect(service.remainingSeconds(now: fixedNow) == nil)
        #expect(tracker.acquired.isEmpty)

        service.apply(.minutes(15))
        #expect(service.isActive)
        #expect(service.mode == .timed(minutes: 15, expiresAt: fixedNow.addingTimeInterval(900)))
        #expect(service.remainingSeconds(now: fixedNow) == 900)
        #expect(service.remainingSeconds(now: fixedNow.addingTimeInterval(300)) == 600)
        #expect(tracker.acquired == [100])
        #expect(tracker.released.isEmpty)

        service.apply(.indefinite)
        #expect(service.mode == .indefinite)
        #expect(service.isActive)
        #expect(service.remainingSeconds(now: fixedNow) == nil)
        #expect(tracker.acquired == [100])
        #expect(tracker.released.isEmpty)

        service.apply(.off)
        service.turnOff()
        #expect(service.mode == .off)
        #expect(!service.isActive)
        #expect(tracker.acquired == [100])
        #expect(tracker.released == [100])

        service.apply(.minutes(60))
        #expect(tracker.acquired == [100, 101])
        service.shutdown()
        #expect(service.mode == .off)
        #expect(tracker.released == [100, 101])
    }

    @Test("Keep Awake timed mode auto-disarms and releases assertion upon expiry")
    func testKeepAwakeTimedExpiryAutoDisarm() async throws {
        struct GateState: Sendable {
            var enteredDuration: Duration?
            var shouldReleaseSleep = false
            var releasedID: UInt32?
        }

        let tracker = MockAssertionTracker()
        let gate = OSAllocatedUnfairLock(initialState: GateState())

        let baseDriver = tracker.driver
        let observingDriver = VitalsKeepAwakeService.AssertionDriver(
            acquire: baseDriver.acquire,
            release: { id in
                baseDriver.release(id)
                gate.withLock { $0.releasedID = id }
            }
        )
        let service = VitalsKeepAwakeService(
            driver: observingDriver,
            sleep: { duration in
                gate.withLock { $0.enteredDuration = duration }
                while !gate.withLock(\.shouldReleaseSleep) {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(2))
                }
                try Task.checkCancellation()
            }
        )
        defer { service.shutdown() }

        service.apply(.minutes(1))
        for _ in 0..<250 where gate.withLock(\.enteredDuration) == nil {
            try await Task.sleep(for: .milliseconds(2))
        }
        let requestedDuration = gate.withLock(\.enteredDuration)
        #expect(requestedDuration == .seconds(60))
        #expect(service.isActive)
        #expect(tracker.acquired.count == 1)
        #expect(tracker.released.isEmpty)

        gate.withLock { $0.shouldReleaseSleep = true }
        for _ in 0..<250 where gate.withLock(\.releasedID) == nil {
            try await Task.sleep(for: .milliseconds(2))
        }
        await service.waitForExpiryTaskForTesting()

        #expect(gate.withLock(\.releasedID) != nil)
        #expect(service.mode == .off)
        #expect(!service.isActive)
        #expect(tracker.released == tracker.acquired)
    }

    @Test("Keep Awake stays off if OS assertion acquisition fails")
    func testKeepAwakeStaysOffOnAcquireFailure() {
        let tracker = MockAssertionTracker()
        tracker.lock.withLock { $0.shouldFailAcquire = true }
        let service = VitalsKeepAwakeService(driver: tracker.driver)

        service.apply(.indefinite)
        #expect(service.mode == .off)
        #expect(tracker.acquired.isEmpty)
        #expect(tracker.released.isEmpty)
    }

    @Test("BatteryThresholdEvaluator respects charging direction, battery presence, and toggle flags")
    func testBatteryThresholdEvaluator() {
        let bothEnabled = BatteryChargeAlertConfig(
            isUpperEnabled: true,
            upperPercent: 80,
            isLowerEnabled: true,
            lowerPercent: 20
        )

        #expect(BatteryThresholdEvaluator.breach(level: 95, isCharging: true, hasBattery: false, config: bothEnabled) == nil)
        #expect(BatteryThresholdEvaluator.breach(level: 10, isCharging: false, hasBattery: false, config: bothEnabled) == nil)

        #expect(BatteryThresholdEvaluator.breach(level: 79, isCharging: true, hasBattery: true, config: bothEnabled) == nil)
        #expect(BatteryThresholdEvaluator.breach(level: 80, isCharging: true, hasBattery: true, config: bothEnabled) == .upperReached(80))
        #expect(BatteryThresholdEvaluator.breach(level: 92, isCharging: false, hasBattery: true, config: bothEnabled) == nil)

        #expect(BatteryThresholdEvaluator.breach(level: 21, isCharging: false, hasBattery: true, config: bothEnabled) == nil)
        #expect(BatteryThresholdEvaluator.breach(level: 20, isCharging: false, hasBattery: true, config: bothEnabled) == .lowerReached(20))
        #expect(BatteryThresholdEvaluator.breach(level: 15, isCharging: true, hasBattery: true, config: bothEnabled) == nil)

        let disabled = BatteryChargeAlertConfig(isUpperEnabled: false, upperPercent: 80, isLowerEnabled: false, lowerPercent: 20)
        #expect(BatteryThresholdEvaluator.breach(level: 95, isCharging: true, hasBattery: true, config: disabled) == nil)
        #expect(BatteryThresholdEvaluator.breach(level: 5, isCharging: false, hasBattery: true, config: disabled) == nil)
    }

    @Test("Battery charge threshold alerts flow through PurahWorkspaceStore alert cascade")
    func testBatteryChargeAlertStoreIntegration() {
        let suite = TestDefaults.uniqueName("vitals_battery_alert_store")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        var deliveredMessages: [String] = []
        store.onAlertToast = { message, _ in
            deliveredMessages.append(message)
        }

        store._vitalsBatteryAlertConfig = BatteryChargeAlertConfig(
            isUpperEnabled: true,
            upperPercent: 80,
            isLowerEnabled: true,
            lowerPercent: 20
        )
        store._vitalsMetricsOverride = HardwareVitalsInfo(
            cpuUsage: 0.1,
            gpuUsage: 0.1,
            memoryUsage: 0.2,
            batteryLevel: 85,
            isCharging: true,
            batteryIsPresent: true
        )

        #expect(store.isPodAlerting(podId: "vitals"))
        store.evaluateAlertDeliveries()
        #expect(deliveredMessages.contains(where: { $0.contains("85") }))

        store._vitalsMetricsOverride = HardwareVitalsInfo(
            cpuUsage: 0.1,
            gpuUsage: 0.1,
            memoryUsage: 0.2,
            batteryLevel: 85,
            isCharging: false,
            batteryIsPresent: true
        )
        store.evaluateAlertDeliveries()
        #expect(!store.isPodAlerting(podId: "vitals"))

        store._vitalsMetricsOverride = HardwareVitalsInfo(
            cpuUsage: 0.1,
            gpuUsage: 0.1,
            memoryUsage: 0.2,
            batteryLevel: 18,
            isCharging: false,
            batteryIsPresent: true
        )
        #expect(store.isPodAlerting(podId: "vitals"))
        store.evaluateAlertDeliveries()
        #expect(deliveredMessages.contains(where: { $0.contains("18") }))
    }

    @Test("VitalsPingHostValidator accepts valid hosts and rejects injection attempts")
    func testPingHostValidator() {
        #expect(VitalsPingHostValidator.sanitize("1.1.1.1") == "1.1.1.1")
        #expect(VitalsPingHostValidator.sanitize("  223.5.5.5 \n") == "223.5.5.5")
        #expect(VitalsPingHostValidator.sanitize("dns.google") == "dns.google")
        #expect(VitalsPingHostValidator.sanitize("2001:4860:4860::8888") == "2001:4860:4860::8888")
        #expect(VitalsPingHostValidator.sanitize("my-router.local") == "my-router.local")

        #expect(VitalsPingHostValidator.sanitize("") == nil)
        #expect(VitalsPingHostValidator.sanitize("   ") == nil)
        #expect(VitalsPingHostValidator.sanitize("-f") == nil)
        #expect(VitalsPingHostValidator.sanitize("-c 100 1.1.1.1") == nil)
        #expect(VitalsPingHostValidator.sanitize("1.1.1.1; rm -rf /") == nil)
        #expect(VitalsPingHostValidator.sanitize("1.1.1.1 && whoami") == nil)
        #expect(VitalsPingHostValidator.sanitize("$(id)") == nil)
        #expect(VitalsPingHostValidator.sanitize("host/path") == nil)
        #expect(VitalsPingHostValidator.sanitize(String(repeating: "a", count: 129)) == nil)
    }

    @Test("VitalsWiFiService.resolveHost resolves built-in presets and gateway seam")
    func testPingTargetHostResolution() {
        #expect(VitalsWiFiService.resolveHost(for: .cloudflare) == "1.1.1.1")
        #expect(VitalsWiFiService.resolveHost(for: .alidns) == "223.5.5.5")
        #expect(VitalsWiFiService.resolveHost(for: .gateway, gatewayResolver: { "192.168.1.1" }) == "192.168.1.1")
        #expect(VitalsWiFiService.resolveHost(for: .gateway, gatewayResolver: { "-bad" }) == nil)
    }

    @Test("HardwareSMCReader dynamically discovers live GPU thermal sensors and fans on Apple Silicon")
    func testLiveSMCDynamicSensorDiscovery() {
        let readings = HardwareSMCReader.thermalReadings()
        if let cpu = readings.cpu {
            #expect(cpu > 1 && cpu < 150)
        }
        if !HardwareSMCReader.isRunningInVirtualMachine && HardwareSMCReader.hasLiveSMCHardware {
            #expect(readings.gpu != nil, "Dynamic SMC discovery must report a real GPU temperature on bare-metal Apple Silicon")
        }
        if let gpu = readings.gpu {
            #expect(gpu > 1 && gpu < 150)
        }
        #expect((0...8).contains(readings.fanCount))
        if readings.fanCount > 0 {
            #expect(readings.fanMinRPM != nil)
            #expect(readings.fanMaxRPM != nil)
        }
        #expect(HardwareSMCReader.selectRepresentativeKeys((0..<42).map { "Tg\(String(format: "%02d", $0))" }, limit: 24).count == 24)
    }

    @Test("VitalsVPNDetector filters idle link-local utun addresses and detects active VPN tunnels")
    func testVPNDetectorNonLinkLocalFilter() {
        let linkLocalV6: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(!VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "utun0", isUp: true, isLoopback: false, addressBytes: linkLocalV6))

        let globalV6: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "utun4", isUp: true, isLoopback: false, addressBytes: globalV6))
        #expect(VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "ipsec0", isUp: true, isLoopback: false, addressBytes: globalV6))

        let loopbackV6: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(!VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "utun1", isUp: true, isLoopback: false, addressBytes: loopbackV6))
        #expect(!VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "en0", isUp: true, isLoopback: false, addressBytes: globalV6))

        #expect(VitalsVPNDetector.isActiveVPNIPv4(interfaceName: "utun3", isUp: true, isLoopback: false, ipAddress: "10.8.0.2"))
        #expect(VitalsVPNDetector.isActiveVPNIPv4(interfaceName: "ppp0", isUp: true, isLoopback: false, ipAddress: "100.64.0.1"))
        #expect(!VitalsVPNDetector.isActiveVPNIPv4(interfaceName: "utun3", isUp: true, isLoopback: false, ipAddress: "169.254.12.3"))
        #expect(!VitalsVPNDetector.isActiveVPNIPv4(interfaceName: "utun3", isUp: true, isLoopback: false, ipAddress: "127.0.0.1"))
        #expect(!VitalsVPNDetector.isActiveVPNIPv4(interfaceName: "utun3", isUp: false, isLoopback: false, ipAddress: "10.8.0.2"))
        #expect(!VitalsVPNDetector.isActiveVPNIPv4(interfaceName: "en0", isUp: true, isLoopback: false, ipAddress: "192.168.1.50"))
    }

    @Test("VitalsPublicIPFetcher returns sanitized IP on demand and rejects malformed payloads")
    func testPublicIPFetcher() async throws {
        let validFetcher = VitalsPublicIPFetcher { url in
            #expect(url == VitalsPublicIPFetcher.endpoint)
            return "  203.0.113.42 \n"
        }
        let ip = try await validFetcher.fetch()
        #expect(ip == "203.0.113.42")

        let maliciousFetcher = VitalsPublicIPFetcher { _ in
            "<html>bad gateway</html>"
        }
        await #expect(throws: VitalsPublicIPError.invalidResponse) {
            _ = try await maliciousFetcher.fetch()
        }
    }

    @Test("ExternalVolumeService filters boot/internal volumes and supports event-driven refresh and mock eject")
    func testExternalVolumeServiceFilteringAndEject() async throws {
        #expect(!ExternalVolumeService.isExternalEjectableVolume(path: "/", isRemovable: false, isEjectable: false, isInternal: true))
        #expect(!ExternalVolumeService.isExternalEjectableVolume(path: "/System/Volumes/Data", isRemovable: true, isEjectable: true, isInternal: false))
        #expect(!ExternalVolumeService.isExternalEjectableVolume(path: "/Volumes/InternalExtra", isRemovable: false, isEjectable: false, isInternal: true))
        #expect(ExternalVolumeService.isExternalEjectableVolume(path: "/Volumes/BackupSSD", isRemovable: false, isEjectable: true, isInternal: false))
        #expect(ExternalVolumeService.isExternalEjectableVolume(path: "/Volumes/SDCard", isRemovable: true, isEjectable: false, isInternal: nil))

        let storage = OSAllocatedUnfairLock(initialState: [
            ExternalVolumeItem(
                id: "/Volumes/ZebraUSB",
                url: URL(fileURLWithPath: "/Volumes/ZebraUSB"),
                name: "ZebraUSB",
                availableBytes: 20_000_000_000,
                totalBytes: 64_000_000_000
            ),
            ExternalVolumeItem(
                id: "/Volumes/AlphaSSD",
                url: URL(fileURLWithPath: "/Volumes/AlphaSSD"),
                name: "AlphaSSD",
                availableBytes: 500_000_000_000,
                totalBytes: 1_000_000_000_000
            )
        ])
        let ejectedPaths = OSAllocatedUnfairLock(initialState: [String]())
        let center = NotificationCenter()

        let service = ExternalVolumeService(
            volumeProvider: { storage.withLock { $0 } },
            ejectAction: { url in
                ejectedPaths.withLock { $0.append(url.path) }
                storage.withLock { items in
                    items.removeAll { $0.url == url }
                }
            },
            notificationCenter: center
        )

        service.startObserving()
        defer { service.stopObserving() }
        #expect(service.volumes.map(\.name) == ["AlphaSSD", "ZebraUSB"])

        let target = try #require(service.volumes.first)
        try await service.eject(target)
        #expect(ejectedPaths.withLock { $0 } == ["/Volumes/AlphaSSD"])
        #expect(service.volumes.map(\.name) == ["ZebraUSB"])
        #expect(service.ejectingIDs.isEmpty)
    }
}

@Suite("Vitals Phase 1 UI & Drawer Render", .serialized)
@MainActor
struct VitalsPhase1UITests {

    @Test("Process search filters by fuzzy name and PID, and SIGKILL removes frozen process")
    func testProcessSearchFilteringAndFrozenRemoval() {
        let suite = TestDefaults.uniqueName("vitals_phase1_proc_search")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let storage = ScopedPluginStorage(pluginId: "vitals-phase1-procs", defaults: defaults)
        let state = VitalsPluginState(storage: storage)

        let sample = [
            ProcessInfoItem(id: 1, name: "launchd", cpuPercent: 0.4, memoryPercent: 0.2, memoryMB: 45),
            ProcessInfoItem(id: 4210, name: "Xcode", cpuPercent: 64.0, memoryPercent: 8.5, memoryMB: 4_200),
            ProcessInfoItem(id: 5192, name: "WindowServer", cpuPercent: 18.0, memoryPercent: 2.1, memoryMB: 980),
            ProcessInfoItem(id: 8831, name: "Safari", cpuPercent: 5.5, memoryPercent: 3.0, memoryMB: 1_400)
        ]

        #expect(state.filteredProcesses(live: sample).map(\.id) == [1, 4210, 5192, 8831])

        state.processSearchText = "xcd"
        #expect(state.filteredProcesses(live: sample).map(\.id) == [4210])

        state.processSearchText = "8831"
        #expect(state.filteredProcesses(live: sample).map(\.id) == [8831])

        state.clearProcessSearch()
        state.toggleProcessListPause(currentProcesses: sample)
        state.removeFrozenProcess(pid: 4210)
        #expect(state.displayedProcesses(live: []).map(\.id) == [1, 5192, 8831])

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let drawer = HardwareVitalsDrawerView(state: state, store: store)

        let pid1Entries = drawer.processRowContextMenuEntries(for: sample[0])
        let pid1Items = pid1Entries.compactMap { entry -> PurahDropdownItem? in
            if case .item(let item) = entry { return item }
            return nil
        }
        #expect(pid1Items.map(\.id) == ["proc-copy-1", "proc-reveal-1", "handoff-send-to"])
        #expect(pid1Items.allSatisfy { !$0.isDestructive })

        let xcodeEntries = drawer.processRowContextMenuEntries(for: sample[1])
        let xcodeItems = xcodeEntries.compactMap { entry -> PurahDropdownItem? in
            if case .item(let item) = entry { return item }
            return nil
        }
        #expect(xcodeItems.map(\.id) == [
            "proc-copy-4210",
            "proc-reveal-4210",
            "handoff-send-to",
            "proc-sigterm-4210",
            "proc-sigkill-4210"
        ])
        #expect(xcodeItems.last?.isDestructive == true)
    }

    @Test("VitalsPluginState persists battery alert config, ping target, and fetches public IP on demand")
    func testStatePersistenceAndOnDemandPublicIP() async {
        let suite = TestDefaults.uniqueName("vitals_phase1_state_persist")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let storage = ScopedPluginStorage(pluginId: "vitals-phase1-state", defaults: defaults)
        let state = VitalsPluginState(storage: storage)

        let alertConfig = BatteryChargeAlertConfig(
            isUpperEnabled: true,
            upperPercent: 85,
            isLowerEnabled: true,
            lowerPercent: 15
        )
        state.setBatteryAlertConfig(alertConfig)
        state.setPingTarget(.alidns)

        let reloaded = VitalsPluginState(storage: storage)
        #expect(reloaded.batteryAlertConfig == alertConfig)
        #expect(reloaded.pingTarget == .alidns)

        #expect(state.publicIPState == .idle)
        let mockFetcher = VitalsPublicIPFetcher { _ in "198.51.100.77" }
        await state.fetchPublicIP(using: mockFetcher)
        #expect(state.publicIPState == .loaded("198.51.100.77"))

        VitalsWiFiService.shared.setPingTarget(.cloudflare)
    }

    @Test("HardwareVitalsDrawerView renders Procs search, Power controls (battery & desktop), and Net/Disk actions cleanly")
    func testPhase1DrawerRenderMatrix() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-vitals-phase1-render-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = TestDefaults.uniqueName("vitals_phase1_render")
        let defaults = TestDefaults.make(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        let storage = ScopedPluginStorage(pluginId: "vitals-phase1-render", defaults: defaults)
        let state = VitalsPluginState(storage: storage)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        let makeService: (Bool) -> HardwareVitalsService = { hasBattery in
            let svc = HardwareVitalsService(
                storageDirectory: directory,
                processNetworkSampler: ProcessNetworkSampler(runner: { nil }),
                diskIOProbe: { (0, 0, 0, 0) },
                batteryProbe: {
                    (
                        level: 82,
                        isCharging: true,
                        source: "AC Power",
                        healthPercent: 94,
                        cycleCount: 112,
                        temperatureCelsius: 30,
                        isPresent: hasBattery,
                        voltageVolts: 12.4,
                        chargeWatts: 22,
                        timeRemainingMinutes: 45,
                        condition: "Normal",
                        systemWatts: 18,
                        systemVolts: 20,
                        systemAmps: 0.9,
                        adapterWatts: 96,
                        maxCapacityMAh: 5_100,
                        designCapacityMAh: 5_500
                    )
                }
            )
            svc.isDrawerVisible = true
            svc.refreshMetrics(includeProcesses: false)
            return svc
        }

        let laptopService = makeService(true)
        let desktopService = makeService(false)
        defer {
            laptopService.stopMonitoring()
            desktopService.stopMonitoring()
        }

        let mockKeepAwake = VitalsKeepAwakeService(
            driver: .init(acquire: { _ in 42 }, release: { _ in }),
            sleep: { _ in
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
        )
        defer { mockKeepAwake.shutdown() }
        mockKeepAwake.apply(.minutes(60))

        let mockVolumes = ExternalVolumeService(
            volumeProvider: {
                [
                    ExternalVolumeItem(
                        id: "/Volumes/WorkSSD",
                        url: URL(fileURLWithPath: "/Volumes/WorkSSD"),
                        name: "WorkSSD",
                        availableBytes: 420_000_000_000,
                        totalBytes: 1_000_000_000_000
                    )
                ]
            },
            ejectAction: { _ in },
            notificationCenter: NotificationCenter()
        )
        mockVolumes.refresh()

        let processes = [
            ProcessInfoItem(id: 101, name: "Xcode", cpuPercent: 52.0, memoryPercent: 4.5, memoryMB: 2_048),
            ProcessInfoItem(id: 202, name: "Safari", cpuPercent: 11.2, memoryPercent: 2.0, memoryMB: 960),
            ProcessInfoItem(id: 303, name: "Terminal", cpuPercent: 3.1, memoryPercent: 0.4, memoryMB: 180)
        ]

        state.dashboardTab = .processes
        state.clearProcessSearch()
        let procsResting = try render(HardwareVitalsDrawerView(
            state: state,
            store: store,
            service: laptopService,
            historyOverride: [:],
            processesOverride: processes,
            keepAwakeService: mockKeepAwake
        ))
        state.isProcessSearchPresented = true
        state.processSearchText = "Xcode"
        let procsSearching = try render(HardwareVitalsDrawerView(
            state: state,
            store: store,
            service: laptopService,
            historyOverride: [:],
            processesOverride: processes,
            keepAwakeService: mockKeepAwake
        ))
        #expect(inkPixelCount(procsSearching) > 500)
        #expect(differingPixelCount(procsResting, procsSearching) > 100)
        state.clearProcessSearch()

        state.dashboardTab = .power
        state.setBatteryAlertConfig(BatteryChargeAlertConfig(isUpperEnabled: true, upperPercent: 80, isLowerEnabled: true, lowerPercent: 20))
        let powerLaptop = try render(HardwareVitalsDrawerView(
            state: state,
            store: store,
            service: laptopService,
            historyOverride: [:],
            keepAwakeService: mockKeepAwake
        ))
        #expect(inkPixelCount(powerLaptop) > 500)

        let powerDesktop = try render(HardwareVitalsDrawerView(
            state: state,
            store: store,
            service: desktopService,
            historyOverride: [:],
            keepAwakeService: mockKeepAwake
        ))
        #expect(inkPixelCount(powerDesktop) > 400)

        #expect(HardwareVitalsDrawerView.ioContentNaturalHeight == 378)
        state.dashboardTab = .io
        state.publicIPState = .loaded("203.0.113.9")
        let ioWithVolumes = try render(HardwareVitalsDrawerView(
            state: state,
            store: store,
            service: laptopService,
            historyOverride: [:],
            keepAwakeService: mockKeepAwake,
            externalVolumeService: mockVolumes
        ), size: CGSize(width: 400, height: 430))
        #expect(inkPixelCount(ioWithVolumes) > 500)
    }

    private func render(
        _ view: some View,
        size: CGSize = CGSize(width: 400, height: 340)
    ) throws -> NSBitmapImageRep {
        let root = view
            .frame(width: size.width, height: size.height)
            .background(Color.black)
            .environment(\.colorScheme, .dark)

        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        let scale: CGFloat = 2
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int((size.width * scale).rounded()),
                pixelsHigh: Int((size.height * scale).rounded()),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap
    }

    private func inkPixelCount(_ bitmap: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let brightness = Double(color.redComponent) + Double(color.greenComponent) + Double(color.blueComponent)
                if Double(color.alphaComponent) > 0.1, brightness > 0.12 {
                    count += 1
                }
            }
        }
        return count
    }

    private func differingPixelCount(_ first: NSBitmapImageRep, _ second: NSBitmapImageRep) -> Int {
        guard first.pixelsWide == second.pixelsWide, first.pixelsHigh == second.pixelsHigh else { return 0 }
        var count = 0
        for y in 0..<first.pixelsHigh {
            for x in 0..<first.pixelsWide {
                guard let a = first.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let b = second.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let delta = abs(a.redComponent - b.redComponent)
                    + abs(a.greenComponent - b.greenComponent)
                    + abs(a.blueComponent - b.blueComponent)
                if delta > 0.05 { count += 1 }
            }
        }
        return count
    }
}
