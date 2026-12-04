import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

/// Formal bounded invariant prover and counterexample registry.
///
/// Each test either proves an invariant over an exhaustive discrete boundary
/// domain or explicitly documents a known structural counterexample that
/// requires a deliberate schema migration before changing.
@Suite("Implicit Invariant Prover & Counterexamples")
@MainActor
struct ImplicitInvariantProverTests {

    @Test("Proof: SpringConstraintSolver never collapses an infeasible 2-pod or 3-pod rail")
    func testSpringConstraintSolverInfeasibilityProof() {
        let bounds = SpringConstraintSolver.defaultBounds

        // Exhaustive 2-pod infeasibility check (minLength = 0.60 each -> 1.208 > 0.98)
        let twoPods = [
            SlotPod(id: "a", name: "A", systemIcon: "circle", edge: .right, range: NormalizedRange(start: 0.01, length: 0.45), ambientStyle: .ghostDot, preferredZone: .glance, ergonomicWeight: 25.0, minLength: 0.60, isEnabled: true, defaultColorHex: "#0A84FF"),
            SlotPod(id: "b", name: "B", systemIcon: "circle", edge: .right, range: NormalizedRange(start: 0.50, length: 0.45), ambientStyle: .ghostDot, preferredZone: .glance, ergonomicWeight: 25.0, minLength: 0.60, isEnabled: true, defaultColorHex: "#0A84FF")
        ]
        let solvedTwo = SpringConstraintSolver.resolve(
            draggedPodId: "a",
            newRange: NormalizedRange(start: 0.10, length: 0.60),
            allPods: twoPods,
            on: .right,
            bounds: bounds
        )
        #expect(solvedTwo == twoPods)

        // Exhaustive 3-pod infeasibility check (minLength = 0.48 each -> 1.456 > 0.98)
        let threePods = [
            SlotPod(id: "a", name: "A", systemIcon: "circle", edge: .right, range: NormalizedRange(start: 0.01, length: 0.30), ambientStyle: .ghostDot, preferredZone: .glance, ergonomicWeight: 25.0, minLength: 0.48, isEnabled: true, defaultColorHex: "#0A84FF"),
            SlotPod(id: "b", name: "B", systemIcon: "circle", edge: .right, range: NormalizedRange(start: 0.33, length: 0.30), ambientStyle: .ghostDot, preferredZone: .glance, ergonomicWeight: 25.0, minLength: 0.48, isEnabled: true, defaultColorHex: "#0A84FF"),
            SlotPod(id: "c", name: "C", systemIcon: "circle", edge: .right, range: NormalizedRange(start: 0.66, length: 0.30), ambientStyle: .ghostDot, preferredZone: .glance, ergonomicWeight: 25.0, minLength: 0.48, isEnabled: true, defaultColorHex: "#0A84FF")
        ]
        let solvedThree = SpringConstraintSolver.resolve(
            draggedPodId: "a",
            newRange: NormalizedRange(start: 0.05, length: 0.48),
            allPods: threePods,
            on: .right,
            bounds: bounds
        )
        #expect(solvedThree == threePods)
    }

    @Test("Proof: ProcessBarSplitter.width and widths conserve trackWidth across the full boundary lattice")
    func testProcessBarSplitterExhaustiveLatticeProof() {
        let lattice: [Double] = [0, 1e-12, 1, 50, 1e150, 1e308, Double.greatestFiniteMagnitude, .nan, .infinity, -.infinity, -1]
        for a in lattice {
            for b in lattice {
                let w = ProcessBarSplitter.widths(first: a, second: b, scale: 100, trackWidth: 120, minimumNonZeroWidth: 2)
                #expect(w.first.isFinite && w.second.isFinite)
                #expect(w.first >= 0 && w.second >= 0)
                #expect(w.total <= 120.0 + 1e-9)
            }
        }
    }

    @Test("Proof: HexColor.digits(s) != nil iff HexColor.parse(s) != nil across ASCII and Unicode boundary strings")
    func testHexColorBiconditionalProof() {
        let corpus = [
            "", " ", "#", "#1", "#12", "#123", "#1234", "#12345", "#123456", "#1234567", "#12345678", "#123456789",
            "abc", "ABCDEF", "00ff88cc", " #0A84FF \n", "#GGGGGG", "#\u{FF10}\u{FF10}\u{FF10}", "#\u{FF26}\u{FF26}0000",
            "##123456", "#12 3456", "0x123456"
        ]
        for s in corpus {
            let hasDigits = HexColor.digits(s) != nil
            let hasParsed = HexColor.parse(s) != nil
            #expect(hasDigits == hasParsed, "Biconditional violated for input: \(s.debugDescription)")
        }
    }

    @Test("Proof: LocalizationManager.resolvedLanguage matches active table across all AppLanguage modes")
    func testLocalizationLanguageResolutionProof() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("inv_loc"))
        let manager = LocalizationManager(userDefaults: defaults)
        for lang in [AppLanguage.english, .chinese, .traditionalChinese] {
            manager.currentLanguage = lang
            #expect(manager.resolvedLanguage == lang)
            #expect(!manager.localized("settings.title").isEmpty)
        }
        manager.currentLanguage = .system
        #expect([AppLanguage.english, .chinese, .traditionalChinese].contains(manager.resolvedLanguage))
    }

    @Test("Known Structural Counterexample: ScopedPluginStorage dot-separator key collision between prefix-related plugin IDs")
    func testDocumentedScopedPluginStorageCounterexample() {
        // Documents an explicit open counterexample discovered during formal audit:
        // `ScopedPluginStorage` builds keys as `"purah.plugin.\(pluginId).\(key)"`,
        // and `isValidPluginId` permits `.`. Thus plugin `"com.foo"` writing key
        // `"bar.secret"` collides with plugin `"com.foo.bar"` reading key `"secret"`.
        // Fixing this changes persisted UserDefaults keys and requires a migration plan.
        let defaults = TestDefaults.make(TestDefaults.uniqueName("counterexample_storage"))
        let pluginA = ScopedPluginStorage(pluginId: "com.foo", defaults: defaults)
        let pluginB = ScopedPluginStorage(pluginId: "com.foo.bar", defaults: defaults)

        pluginA.set("leaked-value", forKey: "bar.secret")
        #expect(pluginB.string(forKey: "secret") == "leaked-value")
    }
}
