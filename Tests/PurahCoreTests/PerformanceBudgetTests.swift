// Tests/PurahCoreTests/PerformanceBudgetTests.swift
import Testing
import Foundation
import AppKit
import Darwin
@testable import PurahCore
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

    @Test("Docked rail windows add near-zero idle CPU with no runaway timers")
    @MainActor
    func testDockedIdleCPUBudget() async throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let suiteName = TestDefaults.uniqueName("test_idle_cpu_budget")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Measure the test-runner process baseline first so background work
        // left over from earlier suites in a shared xctest run does not look
        // like AmbientRailWindow idle cost.
        let baselineCPUPercent = try await Self.sampleProcessCPUPercent(over: .milliseconds(500))

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let leftWindow = AmbientRailWindow(edge: .left, screen: screen, store: store)
        let rightWindow = AmbientRailWindow(edge: .right, screen: screen, store: store)
        defer {
            leftWindow.close()
            rightWindow.close()
        }

        // Let initial layout and SwiftUI hosting settle before sampling idle CPU.
        try await Task.sleep(for: .milliseconds(250))

        let dockedCPUPercent = try await Self.sampleProcessCPUPercent(over: .seconds(1))
        let addedCPUPercent = max(dockedCPUPercent - baselineCPUPercent, 0.0)

        // Generous ceiling for shared CI runners while catching runaway timers
        // or accidental TimelineView loops (which routinely burn 15-40% CPU).
        #expect(
            addedCPUPercent < 8.0,
            "Docked rail windows added \(String(format: "%.2f", addedCPUPercent))% CPU (baseline \(String(format: "%.2f", baselineCPUPercent))%, docked \(String(format: "%.2f", dockedCPUPercent))%), budget is 8%"
        )
        print("Docked idle CPU delta (1s window): +\(String(format: "%.2f", addedCPUPercent))% (baseline \(String(format: "%.2f", baselineCPUPercent))%, docked \(String(format: "%.2f", dockedCPUPercent))%)")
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
