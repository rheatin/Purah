// Tests/PurahCoreTests/PerformanceBudgetTests.swift
import Testing
import Foundation
import AppKit
import Darwin
@testable import PurahCore
@testable import PurahUI
@testable import PurahApp

/// Latency and allocation budgets for the paths that run while the cursor is
/// moving.
///
/// These exist because the app makes specific performance promises —
/// `compactCanvasWidth` saves framebuffer memory, edge triggers respond within a
/// dwell window, 60/120 FPS visuals — and none of them were guarded. Background
/// apps degrade gradually: nobody files a bug for "the rail feels slightly
/// heavy now", so a budget is the only thing that notices.
///
/// Budgets are set generously (roughly 10x the measured figure on a developer
/// Mac). The intent is to catch an order-of-magnitude regression — an accidental
/// O(n²), a synchronous disk read on the hot path — not to police a few
/// microseconds of noise. A tight budget on shared CI hardware fails randomly
/// and gets deleted, which is worse than no budget at all.
@Suite("Performance Budget Tests", .serialized)
struct PerformanceBudgetTests {

    private static func makePods(count: Int) -> [SlotPod] {
        (0..<count).map { idx in
            SlotPod(
                id: "pod-\(idx)",
                nameKey: "pod.\(idx)",
                defaultName: "Pod \(idx)",
                systemIcon: "circle",
                edge: idx % 2 == 0 ? .left : .right,
                range: NormalizedRange(start: Double(idx) / Double(count), length: 0.08),
                ambientStyle: .ghostDot,
                preferredZone: .goldenAction,
                ergonomicWeight: 1.0,
                isEnabled: true
            )
        }
    }

    /// Median of a handful of runs, after a warm-up.
    ///
    /// A single sample is too noisy on a machine doing anything else; the median
    /// of five ignores one pathological scheduling hiccup.
    private static func measure(_ runs: Int = 5, _ body: () -> Void) -> Double {
        body() // warm-up: pays for first-call lazy caches
        var samples: [Double] = []
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    @Test("Dragging a pod re-solves the rail cheaply")
    func testDragSolveLatency() {
        // This runs on every mouse-drag frame while the user sculpts a rail.
        let pods = Self.makePods(count: 10)
        let draggedId = try! #require(pods.first(where: { $0.edge == .left })?.id)

        let ms = Self.measure {
            _ = SpringConstraintSolver.resolve(
                draggedPodId: draggedId,
                newRange: NormalizedRange(start: 0.30, length: 0.12),
                allPods: pods,
                on: .left
            )
        }
        #expect(ms < 2.0, "Drag re-solve took \(ms)ms, budget is 2ms")
        print("Drag re-solve (10 pods): \(ms)ms")
    }

    @Test("Building the diagnostics report stays readable, not a hang")
    @MainActor
    func testDiagnosticReportLatency() {
        // This runs when the user opens the Diagnostics pane. It walks 200 log
        // entries and reads the crash log; if it ever started doing real work
        // per entry, the pane would appear frozen.
        for i in 0..<300 {
            DiagnosticLogger.shared.info("Perf", "synthetic entry \(i)")
        }

        let ms = Self.measure {
            _ = DiagnosticLogger.shared.generateReport()
        }
        #expect(ms < 50.0, "Report generation took \(ms)ms, budget is 50ms")
        print("Diagnostics report: \(ms)ms")
    }

    /// Process CPU time (user + system, in seconds) via `getrusage(RUSAGE_SELF)`.
    private static func currentProcessCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
        let sys = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
        return user + sys
    }

    /// Samples process CPU % over `duration` using `getrusage(RUSAGE_SELF)`.
    private static func sampleProcessCPUPercent(over duration: Duration) async throws -> Double {
        let cpuBefore = currentProcessCPUSeconds()
        let wallBefore = DispatchTime.now().uptimeNanoseconds
        try await Task.sleep(for: duration)
        let cpuDelta = max(currentProcessCPUSeconds() - cpuBefore, 0.0)
        let wallDelta = max(Double(DispatchTime.now().uptimeNanoseconds - wallBefore) / 1_000_000_000.0, 0.001)
        return (cpuDelta / wallDelta) * 100.0
    }

    @Test("Docked rail windows stay low idle CPU in an isolated process")
    @MainActor
    func testDockedIdleCPUBudget() async throws {
        // `getrusage(RUSAGE_SELF)` aggregates every thread in the xctest
        // process. Inside a 170-suite shared test run, earlier suites leave
        // 6-20% background CPU noise that swamps a single-digit idle budget.
        // The dedicated CI step runs this suite in a clean process with
        // `PURAH_IDLE_CPU_GATE=1`.
        guard ProcessInfo.processInfo.environment["PURAH_IDLE_CPU_GATE"] == "1" else { return }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let suiteName = TestDefaults.uniqueName("test_idle_cpu_budget")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baselineCPUPercent = try await Self.sampleProcessCPUPercent(over: .milliseconds(500))

        let store = PurahWorkspaceStore(userDefaults: defaults)
        // Match `testAmbientRailWindowCompactMemory`: measure the quiet docked
        // rail without an active alert animation.
        store.isAlertMasterEnabled = false
        let leftWindow = AmbientRailWindow(edge: .left, screen: screen, store: store)
        let rightWindow = AmbientRailWindow(edge: .right, screen: screen, store: store)
        defer {
            leftWindow.close()
            rightWindow.close()
        }

        // Flush initial SwiftUI hosting layout and allow virtualized CI
        // software compositing to finish its cold first-frame work.
        leftWindow.contentView?.layoutSubtreeIfNeeded()
        rightWindow.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(1))

        let sample1 = try await Self.sampleProcessCPUPercent(over: .milliseconds(600))
        let sample2 = try await Self.sampleProcessCPUPercent(over: .milliseconds(600))
        let dockedCPUPercent = min(sample1, sample2)
        let addedCPUPercent = max(dockedCPUPercent - baselineCPUPercent, 0.0)

        // Generous ceiling for virtualized CI runners while catching runaway
        // timers or accidental TimelineView loops.
        #expect(
            addedCPUPercent < 12.0,
            "Docked rail windows added \(String(format: "%.2f", addedCPUPercent))% steady-state CPU (baseline \(String(format: "%.2f", baselineCPUPercent))%, windows \(String(format: "%.2f", sample1))% / \(String(format: "%.2f", sample2))%), budget is 12%"
        )
        print("Docked idle CPU delta: +\(String(format: "%.2f", addedCPUPercent))% (baseline \(String(format: "%.2f", baselineCPUPercent))%, windows \(String(format: "%.2f", sample1))% / \(String(format: "%.2f", sample2))%)")
    }

    @Test("Live background services stay low-CPU and keep MainActor responsive at idle")
    @MainActor
    func testLiveServicesIdleEnergyAndResponsivenessBudget() async throws {
        let suiteName = TestDefaults.uniqueName("test_live_services_idle_budget")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vitalsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-live-budget-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: vitalsDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let vitals = HardwareVitalsService(storageDirectory: vitalsDir)
        let (clipboard, cleanupClipboard) = SystemClipboardSyncService.createIsolatedTestService()
        let alertMonitor = AlertDeliveryMonitor(store: store)
        defer {
            vitals.stopMonitoring()
            clipboard.stopListening()
            alertMonitor.stop()
            cleanupClipboard()
        }

        let baselineCPUPercent = try await Self.sampleProcessCPUPercent(over: .milliseconds(300))

        // Start all three live ambient background services simultaneously.
        vitals.startMonitoring(interval: 1.0)
        clipboard.startListening()
        alertMonitor.start()
        #expect(vitals.isMonitoring)
        #expect(clipboard.isListening)

        // Probe MainActor hop responsiveness from a background task across a
        // full 1.2s window covering at least one 1Hz Vitals off-main probe,
        // two 500ms Clipboard ticks, and one 1Hz AlertDeliveryMonitor tick.
        let hopSamplesMs: [Double] = try await Task.detached(priority: .utility) {
            var samples: [Double] = []
            samples.reserveCapacity(12)
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(100))
                let start = DispatchTime.now().uptimeNanoseconds
                await MainActor.run { _ = store.pods.count }
                let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                samples.append(elapsedMs)
            }
            return samples
        }.value

        let sortedHops = hopSamplesMs.sorted()
        let medianMainActorHopMs = sortedHops[sortedHops.count / 2]
        let maxMainActorHopMs = sortedHops.last ?? 0.0

        let liveCPUPercent = try await Self.sampleProcessCPUPercent(over: .milliseconds(1_000))
        let addedCPUPercent = max(liveCPUPercent - baselineCPUPercent, 0.0)

        let isDedicatedGate = ProcessInfo.processInfo.environment["PURAH_IDLE_CPU_GATE"] == "1"

        // Offloading Vitals IOKit/SMC/CoreWLAN probes off MainActor keeps UI
        // turn-around crisp even during live 1Hz telemetry ticks. In a shared
        // parallel multi-suite run, use median hop latency to ignore one-off
        // stalls caused by unrelated suites; enforce strict peak latency in the
        // dedicated CI gate (`PURAH_IDLE_CPU_GATE=1`).
        #expect(
            medianMainActorHopMs < 100.0,
            "Median MainActor hop latency was \(String(format: "%.2f", medianMainActorHopMs))ms while live services ran (budget is 100ms)"
        )
        if isDedicatedGate {
            #expect(
                maxMainActorHopMs < 100.0,
                "Peak MainActor hop latency was \(String(format: "%.2f", maxMainActorHopMs))ms in dedicated idle gate (budget is 100ms)"
            )
        }

        let cpuCeiling = isDedicatedGate ? 12.0 : 40.0
        #expect(
            addedCPUPercent < cpuCeiling,
            "Live idle services added \(String(format: "%.2f", addedCPUPercent))% CPU (baseline \(String(format: "%.2f", baselineCPUPercent))%, live \(String(format: "%.2f", liveCPUPercent))%), budget is \(cpuCeiling)%"
        )

        vitals.stopMonitoring()
        clipboard.stopListening()
        alertMonitor.stop()
        #expect(!vitals.isMonitoring)
        #expect(!clipboard.isListening)
        print("Live services idle: medianMainActorHop=\(String(format: "%.2f", medianMainActorHopMs))ms, maxMainActorHop=\(String(format: "%.2f", maxMainActorHopMs))ms, cpuDelta=+\(String(format: "%.2f", addedCPUPercent))%")
    }

    @Test("Revision-keyed PurahSurfaceTokens cache stays O(1) across 1,000 hot-path lookups")
    @MainActor
    func testSurfaceTokenCacheHotPathBudget() {
        // Warm cache once.
        _ = ThemeManager.shared.surfaceTokens(for: .dark)

        let ms = Self.measure {
            for _ in 0..<1000 {
                _ = ThemeManager.shared.surfaceTokens(for: .dark)
            }
        }
        #expect(ms < 10.0, "1,000 cached surface token lookups took \(ms)ms, budget is 10ms")
        print("1,000 cached PurahSurfaceTokens lookups: \(String(format: "%.3f", ms))ms")
    }

    @Test("Revision-keyed rail layout cache stays O(1) across 1,000 hot-path queries")
    @MainActor
    func testLayoutCacheHotPathBudget() {
        let suiteName = TestDefaults.uniqueName("test_layout_cache_budget")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        // Warm cache once.
        _ = store.resolvedPhysicalLayout(for: .right, totalHeight: 923.0)

        let ms = Self.measure {
            for _ in 0..<1000 {
                _ = store.resolvedPhysicalLayout(for: .right, totalHeight: 923.0)
            }
        }
        #expect(ms < 10.0, "1,000 cached rail layout lookups took \(ms)ms, budget is 10ms")
        print("1,000 cached rail layout lookups: \(String(format: "%.3f", ms))ms")
    }
}
