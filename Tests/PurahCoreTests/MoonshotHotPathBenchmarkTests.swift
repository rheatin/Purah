import Testing
import Foundation
import SwiftUI
@testable import PurahCore
@testable import PurahUI

/// Deterministic release-mode hot-path benchmark suite.
///
/// Each benchmark runs 7 timed trials after a warmup pass, computes a real
/// checksum over every call's output (preventing dead-code elimination and
/// verifying output parity), and prints median + range in ns/op.
///
/// Run in release mode via:
///   ./scripts/run-moonshot-bench.sh
@Suite("Moonshot Hot-Path Benchmarks", .serialized)
@MainActor
struct MoonshotHotPathBenchmarkTests {
    private static let trials = 7

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct BenchStats {
        let name: String
        let medianNs: Double
        let minNs: Double
        let maxNs: Double
        let iterationsPerTrial: Int
        let checksum: UInt64
    }

    private static func measure(
        name: String,
        iterations: Int,
        warmup: Int = 20,
        body: () -> UInt64
    ) -> BenchStats {
        var warmSum: UInt64 = 0
        for _ in 0..<warmup {
            warmSum &+= body()
        }

        var samplesNs: [Double] = []
        samplesNs.reserveCapacity(trials)
        var finalChecksum: UInt64 = 0
        let clock = ContinuousClock()

        for _ in 0..<trials {
            var acc: UInt64 = 0
            let elapsed = clock.measure {
                for _ in 0..<iterations {
                    acc &+= body()
                }
            }
            let comps = elapsed.components
            let totalNs = Double(comps.seconds) * 1_000_000_000.0 + Double(comps.attoseconds) / 1_000_000_000.0
            samplesNs.append(totalNs / Double(iterations))
            finalChecksum = acc
        }

        let sorted = samplesNs.sorted()
        let median = sorted[sorted.count / 2]
        let stats = BenchStats(
            name: name,
            medianNs: median,
            minNs: sorted.first ?? median,
            maxNs: sorted.last ?? median,
            iterationsPerTrial: iterations,
            checksum: finalChecksum ^ (warmSum & 0)
        )
        print(
            String(
                format: "BENCH %-32s median_ns=%10.1f min_ns=%10.1f max_ns=%10.1f iters=%d checksum=%llu",
                (stats.name as NSString).utf8String!,
                stats.medianNs,
                stats.minNs,
                stats.maxNs,
                stats.iterationsPerTrial,
                stats.checksum
            )
        )
        return stats
    }

    @Test("Benchmark 5 Purah hot paths with output checksums")
    func testRunAllHotPathBenchmarks() throws {
        // 1. JS plugin steady-state frame reads (railBar + header + stepped + hasExport)
        let exampleDir = Self.repoRoot.appendingPathComponent("Examples/PurahExampleJSPlugin", isDirectory: true)
        let jsDefaults = TestDefaults.make(TestDefaults.uniqueName("bench_js"))
        let jsStore = PurahWorkspaceStore(userDefaults: jsDefaults)
        let jsLoader = JSPluginLoader(userDefaults: jsDefaults)
        let jsPlugin = try jsLoader.loadPlugin(from: exampleDir)
        defer { jsLoader.unloadPlugin(id: jsPlugin.manifest.id) }

        let jsCtx = PurahPluginContext(
            pod: jsPlugin.manifest.makeDefaultSlotPod(),
            edge: .right,
            railWidth: 8,
            slotHeight: 200,
            drawerWidth: 290,
            isExpanded: true,
            isPinned: false,
            accentColor: ThemeManager.shared.palette.primaryAccent,
            palette: ThemeManager.shared.palette,
            store: jsStore,
            visibleSubItemIds: [],
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
        let jsStats = Self.measure(name: "js_plugin_frame_reads", iterations: 120, warmup: 10) {
            var h: UInt64 = 0
            let rail = jsPlugin.railBarDescriptor(context: jsCtx)
            if case .gauge(let segs, _, _, _) = rail {
                h &+= UInt64(segs.count)
            }
            if let acc = jsPlugin.headerAccessory(context: jsCtx) {
                h &+= UInt64(acc.text.utf8.count)
            }
            let trailing = jsPlugin.headerTrailingItems(context: jsCtx)
            h &+= UInt64(trailing.count)
            let stepped = jsPlugin.steppedItems(context: jsCtx)
            h &+= UInt64(stepped.count)
            if jsPlugin.sandbox.hasExport("renderDrawer") { h &+= 7 }
            return h
        }
        #expect(jsStats.checksum > 0)

        // 2. TagTintContrast.adjustedHex across 16 bright/pastel tag colors
        let sampleHexes = [
            "#0A84FF", "#38BDF8", "#30D158", "#FFD60A",
            "#FF9F0A", "#FF453A", "#BF5AF2", "#64D2FF",
            "#5E5CE6", "#00F5D4", "#FDE047", "#F472B6",
            "#A3E635", "#2DD4BF", "#FB923C", "#FFFFFF"
        ]
        var contrastIdx = 0
        let contrastStats = Self.measure(name: "tag_tint_contrast_light", iterations: 400, warmup: 20) {
            let hex = sampleHexes[contrastIdx & 15]
            contrastIdx &+= 1
            let adjusted = TagTintContrast.adjustedHex(hex: hex, background: TagTintContrast.lightGlassReference)
            var h: UInt64 = 0
            for b in adjusted.utf8 { h = (h &* 31) &+ UInt64(b) }
            return h
        }
        #expect(contrastStats.checksum > 0)

        // 3. HexColor.parse across valid 3/6/8-digit and whitespace-padded inputs
        let parseInputs = [
            "#0A84FF", " #38BDF8 ", "30D158", "#F0A",
            "#FF9F0ACC", "#000000", "#FFFFFF", "1a2b3c",
            "#64D2FF80", " #abc ", "#5E5CE6", "#00F5D4",
            "#FDE047", "#F472B6", "#A3E635", "invalid"
        ]
        var parseIdx = 0
        let parseStats = Self.measure(name: "hex_color_parse", iterations: 8000, warmup: 200) {
            let s = parseInputs[parseIdx & 15]
            parseIdx &+= 1
            guard let c = HexColor.parse(s) else { return 1 }
            return UInt64((c.red * 255).rounded()) &+ UInt64((c.green * 255).rounded()) &+ UInt64((c.blue * 255).rounded())
        }
        #expect(parseStats.checksum > 0)

        // 4. LocalizationManager.localized on .system language
        let locDefaults = TestDefaults.make(TestDefaults.uniqueName("bench_loc"))
        let locManager = LocalizationManager(userDefaults: locDefaults)
        let locKeys = [
            "settings.title", "calendar.empty.title", "todo.empty.title", "help.pin",
            "settings.general", "settings.appearance", "settings.plugins", "settings.about",
            "menu.freezeRails", "menu.settings", "menu.quit", "onboarding.skip",
            "vitals.cpu", "vitals.memory", "notes.untitled", "clipboard.empty"
        ]
        var locIdx = 0
        let locStats = Self.measure(name: "localization_lookup", iterations: 3000, warmup: 100) {
            let key = locKeys[locIdx & 15]
            locIdx &+= 1
            let val = locManager.localized(key)
            return UInt64(val.utf8.count)
        }
        #expect(locStats.checksum > 0)

        // 5. PurahWorkspaceStore.isBreathingActive + resolvedPhysicalLayout steady-state
        let wsDefaults = TestDefaults.make(TestDefaults.uniqueName("bench_ws"))
        let wsStore = PurahWorkspaceStore(userDefaults: wsDefaults)
        let wsStats = Self.measure(name: "workspace_breathing_and_layout", iterations: 2000, warmup: 50) {
            let breathing = wsStore.isBreathingActive(for: .right, totalHeight: 900)
            let layout = wsStore.resolvedPhysicalLayout(for: .right, totalHeight: 900)
            return UInt64(layout.count) &+ (breathing ? 100 : 1)
        }
        #expect(wsStats.checksum > 0)
    }
}
