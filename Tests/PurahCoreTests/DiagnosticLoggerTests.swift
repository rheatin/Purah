// Tests/PurahCoreTests/DiagnosticLoggerTests.swift
import Testing
import Foundation
@testable import PurahCore

@Suite("Diagnostic Logger & System Health Tests", .serialized)
struct DiagnosticLoggerTests {
    @Test("DiagnosticLogger records entries and enforces ring buffer limit")
    func testDiagnosticLoggerRingBuffer() {
        let logger = DiagnosticLogger.shared
        logger.clear()

        logger.info("TestCategory", "Test Message 1")
        logger.warn("TestCategory", "Warning Message 2")
        logger.error("TestCategory", "Error Message 3")

        let entries = logger.recentEntries(limit: 10)
        #expect(entries.count == 3)
        #expect(entries[0].message == "Test Message 1")
        #expect(entries[1].level == .warning)
        #expect(entries[2].level == .error)

        logger.clear()
        #expect(logger.recentEntries().isEmpty)
    }

    @Test("Diagnostic report generation produces non-empty report with system telemetry")
    @MainActor
    func testDiagnosticReportGeneration() {
        let isolated = TestDefaults.make("test_diag_report")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        let report = DiagnosticLogger.shared.generateReport(store: store)

        #expect(report.contains("PROJECT PURAH DIAGNOSTIC REPORT"))
        #expect(report.contains("[HOST SYSTEM]"))
        #expect(report.contains("[MAIN THREAD HEALTH]"))
        #expect(report.contains("[HARDWARE TELEMETRY SNAPSHOT]"))
        #expect(report.contains("[SCRIPT RUNWAY ACTIONS]"))
    }

    @Test("Rail capacity calculation and overload detection")
    @MainActor
    func testRailCapacityCalculation() {
        let isolated = TestDefaults.make("test_diag_capacity")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        let leftRequired = store.totalRequiredHeight(for: .left)
        let rightRequired = store.totalRequiredHeight(for: .right)

        #expect(leftRequired > 0)
        #expect(rightRequired > 0)

        let leftRatio = store.capacityRatio(for: .left)
        #expect(leftRatio >= 0.0)
    }

    @Test("Capacity warning toast callback triggers when rail is overloaded")
    @MainActor
    func testCapacityWarningToastCallback() {
        let isolated = TestDefaults.make("test_diag_toast")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        var toastMessage: String? = nil
        store.onCapacityWarningToast = { msg in
            toastMessage = msg
        }

        store._isScriptsDecomposed = true
        store._isVitalsDecomposed = true
        store.notifyCapacityWarningIfNeeded()

        if store.capacityRatio(for: .left) > 1.0 {
            #expect(toastMessage != nil)
        }

        store._isScriptsDecomposed = false
        store._isVitalsDecomposed = false
    }

    @Test("Diagnostic report includes app version/build, redacts runway.lastOutput, matches log count, and does not leak watchdog")
    @MainActor
    func testDiagnosticReportVersionRedactionCountAndWatchdog() {
        let suiteName = TestDefaults.uniqueName("test_diag_redaction")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let logger = DiagnosticLogger.shared
        logger.stopWatchdog()
        logger.clear()
        defer {
            logger.clear()
            logger.stopWatchdog()
        }

        // Log 150 entries (between 100 and 200) to prove the header count and
        // printed log slice use the exact same snapshot and limit.
        for i in 0..<150 {
            logger.info("CountCheck", "entry-\(i)")
        }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let runway = ScriptRunwayService(defaults: defaults)
        runway.lastOutput = "Authorization: Bearer sk-live-secret-token-42\nsecond secret line"

        let report = logger.generateReport(store: store, runway: runway)

        #expect(report.contains("App Version: Purah v\(PurahCore.version) (build "))
        #expect(!report.contains("sk-live-secret-token-42"), "runway.lastOutput secrets must never appear in diagnostic reports")
        #expect(!report.contains("Authorization: Bearer"), "runway.lastOutput headers must be withheld")
        #expect(report.contains("output withheld"))

        // Verify the header count matches the exact number of printed entries
        // in the RECENT EVENT LOGS section and is >= 150 (not truncated at 100).
        let lines = report.components(separatedBy: .newlines)
        let headerIndex = lines.firstIndex { $0.hasPrefix("-- [RECENT EVENT LOGS (") }
        let crashesIndex = lines.firstIndex { $0 == "-- [RECORDED CRASHES] --" }
        #expect(headerIndex != nil && crashesIndex != nil)
        if let headerIndex, let crashesIndex {
            let headerLine = lines[headerIndex]
            let digits = headerLine.filter(\.isNumber)
            let headerCount = Int(digits) ?? -1
            let printedLogLines = lines[(headerIndex + 1)..<crashesIndex].filter { !$0.isEmpty }
            #expect(headerCount >= 150 && headerCount <= 200, "Expected 150..200 recent entries, header reported \(headerCount)")
            #expect(
                headerCount == printedLogLines.count,
                "RECENT EVENT LOGS header count (\(headerCount)) must match printed log lines (\(printedLogLines.count))"
            )
        }

        let countCheckEntries = lines.filter { $0.contains("[INFO] [CountCheck] entry-") }
        #expect(countCheckEntries.count == 150)

        #expect(
            !logger.isWatchdogRunning,
            "Calling generateReport() must not leave the 1Hz main-thread stall watchdog running when DiagnosticReportView is closed"
        )
    }

    @Test("DiagnosticLogEntry.formattedLine is thread-safe under concurrent formatting")
    func testFormattedLineConcurrentSafety() async {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = DiagnosticLogEntry(
            timestamp: fixedDate,
            level: .info,
            category: "Concurrency",
            message: "safe"
        )
        let expected = entry.formattedLine

        let results = await withTaskGroup(of: [String].self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (0..<100).map { _ in entry.formattedLine }
                }
            }
            var all: [String] = []
            for await batch in group {
                all.append(contentsOf: batch)
            }
            return all
        }

        #expect(results.count == 800)
        #expect(results.allSatisfy { $0 == expected })
    }
}
