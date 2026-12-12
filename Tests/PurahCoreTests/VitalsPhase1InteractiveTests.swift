// Tests/PurahCoreTests/VitalsPhase1InteractiveTests.swift
import Foundation
import os
import Testing
@testable import PurahCore

@Suite("Vitals Phase 1 Core Interactive Services")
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

    // MARK: - 1. VitalsKeepAwakeService

    @Test("Keep Awake state machine transitions off -> timed -> indefinite -> off with balanced acquire/release")
    func testKeepAwakeStateMachineAndAssertionBalance() {
        let tracker = MockAssertionTracker()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        let service = VitalsKeepAwakeService(driver: tracker.driver, now: { fixedNow })

        #expect(service.mode == .off)
        #expect(!service.isActive)
        #expect(service.remainingSeconds(now: fixedNow) == nil)
        #expect(tracker.acquired.isEmpty)

        // Transition off -> timed(15m): acquires once.
        service.setPreset(minutes: 15)
        #expect(service.isActive)
        #expect(service.mode == .timed(minutes: 15, expiresAt: fixedNow.addingTimeInterval(900)))
        #expect(service.remainingSeconds(now: fixedNow) == 900)
        #expect(service.remainingSeconds(now: fixedNow.addingTimeInterval(300)) == 600)
        #expect(tracker.acquired == [100])
        #expect(tracker.released.isEmpty)

        // Switching timed -> indefinite reuses the existing OS assertion (no leak / no double acquire).
        service.setPreset(minutes: nil)
        #expect(service.mode == .indefinite)
        #expect(service.isActive)
        #expect(service.remainingSeconds(now: fixedNow) == nil)
        #expect(tracker.acquired == [100])
        #expect(tracker.released.isEmpty)

        // Idempotent turnOff releases once.
        service.turnOff()
        service.turnOff()
        #expect(service.mode == .off)
        #expect(!service.isActive)
        #expect(tracker.acquired == [100])
        #expect(tracker.released == [100])

        // Re-acquiring after turnOff allocates a fresh assertion and shutdown releases it.
        service.setPreset(minutes: 60)
        #expect(tracker.acquired == [100, 101])
        service.shutdown()
        #expect(service.mode == .off)
        #expect(tracker.released == [100, 101])
    }

    @Test("Keep Awake timed mode auto-disarms and releases assertion upon expiry")
    func testKeepAwakeTimedExpiryAutoDisarm() async throws {
        let tracker = MockAssertionTracker()
        let service = VitalsKeepAwakeService(driver: tracker.driver)

        service.setTimed(duration: 0.04, minutes: 1)
        #expect(service.isActive)
        #expect(tracker.acquired.count == 1)
        #expect(tracker.released.isEmpty)

        // Yield in small increments so heavy parallel MainActor test suites
        // never race the expiryTask's MainActor hop.
        let deadline = Date().addingTimeInterval(2.0)
        while service.isActive && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(service.mode == .off)
        #expect(!service.isActive)
        #expect(tracker.released == tracker.acquired)
    }

    @Test("Keep Awake stays off if OS assertion acquisition fails")
    func testKeepAwakeStaysOffOnAcquireFailure() {
        let tracker = MockAssertionTracker()
        tracker.lock.withLock { $0.shouldFailAcquire = true }
        let service = VitalsKeepAwakeService(driver: tracker.driver)

        service.setPreset(minutes: nil)
        #expect(service.mode == .off)
        #expect(tracker.acquired.isEmpty)
        #expect(tracker.released.isEmpty)
    }

    // MARK: - 2. BatteryThresholdEvaluator & Store Alert Cascade

    @Test("BatteryThresholdEvaluator respects charging direction, battery presence, and toggle flags")
    func testBatteryThresholdEvaluator() {
        let bothEnabled = BatteryChargeAlertConfig(
            isUpperEnabled: true,
            upperPercent: 80,
            isLowerEnabled: true,
            lowerPercent: 20
        )

        // Desktop / no battery never breaches.
        #expect(BatteryThresholdEvaluator.breach(level: 95, isCharging: true, hasBattery: false, config: bothEnabled) == nil)
        #expect(BatteryThresholdEvaluator.breach(level: 10, isCharging: false, hasBattery: false, config: bothEnabled) == nil)

        // Upper breach only when charging AND level >= upperPercent.
        #expect(BatteryThresholdEvaluator.breach(level: 79, isCharging: true, hasBattery: true, config: bothEnabled) == nil)
        #expect(BatteryThresholdEvaluator.breach(level: 80, isCharging: true, hasBattery: true, config: bothEnabled) == .upperReached(80))
        #expect(BatteryThresholdEvaluator.breach(level: 92, isCharging: false, hasBattery: true, config: bothEnabled) == nil)

        // Lower breach only when NOT charging AND level <= lowerPercent.
        #expect(BatteryThresholdEvaluator.breach(level: 21, isCharging: false, hasBattery: true, config: bothEnabled) == nil)
        #expect(BatteryThresholdEvaluator.breach(level: 20, isCharging: false, hasBattery: true, config: bothEnabled) == .lowerReached(20))
        #expect(BatteryThresholdEvaluator.breach(level: 15, isCharging: true, hasBattery: true, config: bothEnabled) == nil)

        // Disabled toggles produce no breach.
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

        // Unplugging clears the upper breach so pod is no longer alerting.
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

        // Dropping to 18% on battery raises lower breach and delivers a new toast.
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

    // MARK: - 3. Ping Host Sanitizer, VPN Filter & Public IP Fetcher

    @Test("VitalsPingHostValidator accepts valid hosts and rejects injection attempts")
    func testPingHostValidator() {
        #expect(VitalsPingHostValidator.sanitize("1.1.1.1") == "1.1.1.1")
        #expect(VitalsPingHostValidator.sanitize("  223.5.5.5 \n") == "223.5.5.5")
        #expect(VitalsPingHostValidator.sanitize("dns.google") == "dns.google")
        #expect(VitalsPingHostValidator.sanitize("2001:4860:4860::8888") == "2001:4860:4860::8888")
        #expect(VitalsPingHostValidator.sanitize("my-router.local") == "my-router.local")

        // Rejects empty, leading flag injection, spaces, shell metacharacters, and oversize inputs.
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

    @Test("VitalsWiFiService.resolveHost resolves presets, gateway seam, and sanitized custom host")
    func testPingTargetHostResolution() {
        #expect(VitalsWiFiService.resolveHost(for: .cloudflare) == "1.1.1.1")
        #expect(VitalsWiFiService.resolveHost(for: .alidns) == "223.5.5.5")
        #expect(VitalsWiFiService.resolveHost(for: .gateway, gatewayResolver: { "192.168.1.1" }) == "192.168.1.1")
        #expect(VitalsWiFiService.resolveHost(for: .gateway, gatewayResolver: { "-bad" }) == nil)
        #expect(VitalsWiFiService.resolveHost(for: .custom("8.8.8.8")) == "8.8.8.8")
        #expect(VitalsWiFiService.resolveHost(for: .custom("-f")) == nil)
    }

    @Test("VitalsVPNDetector filters idle link-local utun addresses and detects active VPN tunnels")
    func testVPNDetectorNonLinkLocalFilter() {
        // Idle macOS utun0..3 with fe80:: link-local IPv6 must NOT trigger VPN pill.
        let linkLocalV6: [UInt8] = [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(!VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "utun0", isUp: true, isLoopback: false, addressBytes: linkLocalV6))

        // Global IPv6 on utun4 or ipsec0 triggers VPN detection.
        let globalV6: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "utun4", isUp: true, isLoopback: false, addressBytes: globalV6))
        #expect(VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "ipsec0", isUp: true, isLoopback: false, addressBytes: globalV6))

        // Loopback / unspecified IPv6 and non-VPN en0 must not trigger.
        let loopbackV6: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        #expect(!VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "utun1", isUp: true, isLoopback: false, addressBytes: loopbackV6))
        #expect(!VitalsVPNDetector.isActiveVPNIPv6(interfaceName: "en0", isUp: true, isLoopback: false, addressBytes: globalV6))

        // IPv4: routable tunnel IP triggers; link-local 169.254.* and 127.* and down interfaces do not.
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

    // MARK: - 4. ExternalVolumeService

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
