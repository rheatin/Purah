// Tests/PurahCoreTests/RailFillAndChipCapacityTests.swift
import Testing
import Foundation
import PurahCore
import PurahUI

/// Rules governing rail fill, WYSIWYG sculpted whitespace, edge-snap sentinels,
/// crowded-rail resizing, cluster reordering, and chip capacity:
///
/// - switching decomposition on resizes the pod once to the height its chips
///   need (a five-role pod left one chip tall used to render exactly one of
///   them, whatever the "max on rail" setting said), while a length sculpted
///   by hand stays exactly as sculpted afterwards;
/// - contiguous top-to-bottom (`0.02 ... 0.98`) / `autoLayoutAll()` rails fill
///   `[safeTop, safeBottom]` proportionally;
/// - hand-sculpted top, bottom, and inter-cluster whitespace is preserved
///   verbatim in Normal Mode, while pods snapped to top (`<= 0.022`) or bottom
///   (`>= 0.978`) stay flush to `safeTop` / `safeBottom`.
@MainActor
@Suite("Rail fill & chip capacity")
struct RailFillAndChipCapacityTests {

    private func makeIsolatedStore(_ label: String) -> (PurahWorkspaceStore, UserDefaults, String) {
        let suite = TestDefaults.uniqueName("test_rail_fill_\(label)")
        let defaults = TestDefaults.make(suite)
        return (PurahWorkspaceStore(userDefaults: defaults), defaults, suite)
    }

    /// Puts exactly `entries` (podId, start, length) on the left rail, alone.
    private func mount(
        _ entries: [(id: String, start: Double, length: Double)],
        on store: PurahWorkspaceStore,
        edge: MountEdge = .left
    ) {
        for idx in store.pods.indices {
            store.pods[idx].isEnabled = false
            store.pods[idx].majorGroupId = nil
        }
        for entry in entries {
            guard let idx = store.pods.firstIndex(where: { $0.id == entry.id }) else {
                Issue.record("Pod \(entry.id) is missing from the store")
                continue
            }
            store.pods[idx].isEnabled = true
            store.pods[idx].edge = edge
            store.pods[idx].pageIndex = 0
            store.pods[idx].range = NormalizedRange(start: entry.start, length: entry.length)
        }
        store.invalidateLayoutCache()
    }

    @Test("A decomposed pod is tall enough to show every chip it reports")
    func decomposedPodFitsItsChips() throws {
        let (store, isolated, suite) = makeIsolatedStore("chips")
        defer { isolated.removePersistentDomain(forName: suite) }

        let storage = ScopedPluginStorage(pluginId: "ai", defaults: isolated)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_railfill_test",
            customStorage: PurahPluginFileStorage(
                pluginId: "ai_railfill_test",
                customBaseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("purah_railfill_\(UUID().uuidString)")
            )
        )
        let state = AIAssistantPluginState(storage: storage, repository: repo)
        let plugin = AIAssistantPlugin(state: state)
        store.registerCapabilityProvider(plugin)
        plugin.onMount(store: store)

        state.maxRailRoles = 5
        var enabled = 0
        for idx in state.rolePresets.indices {
            state.rolePresets[idx].isEnabled = enabled < 5
            if enabled < 5 { enabled += 1 }
        }

        // The pod had been left about one chip tall before the mode switch.
        mount([("ai", 0.30, 0.052)], on: store, edge: .right)
        store.overriddenScreenHeight = 1000.0

        // Switching the mode on is a resize: five roles need five chips, and
        // the pod is grown once to meet them.
        store.togglePodDecomposedInSculptor(podId: "ai")
        #expect(store.isPodDecomposed("ai"))

        let layout = store.resolvedPhysicalLayout(for: .right, totalHeight: 1000.0)
        let item = try #require(layout.first(where: { $0.pod.id == "ai" }))
        let policy = plugin.decomposedPolicy(store: store)

        let chipsThatFit = Int((item.spanH + Double(policy.spacing)) / (Double(policy.minChipHeight) + Double(policy.spacing)))
        #expect(plugin.subItemCount(store: store) == 5)
        #expect(
            chipsThatFit >= plugin.subItemCount(store: store),
            "a \(item.spanH)pt pod only fits \(chipsThatFit) of \(plugin.subItemCount(store: store)) chips"
        )
        #expect(item.spanH >= Double(policy.calculateMinimumHeight(activeCount: 5)) - 0.5)

        // And the sculpted length wins afterwards: shortening it on purpose is
        // not inflated back to the chips' height.
        store.updatePodRange(id: "ai", newRange: NormalizedRange(start: 0.30, length: 0.08))
        let shortened = try #require(
            store.resolvedPhysicalLayout(for: .right, totalHeight: 1000.0)
                .first(where: { $0.pod.id == "ai" })
        )
        #expect(shortened.spanH <= 90.0)
    }

    @Test("Contiguous auto-laid-out rail (0.02...0.98) fills [safeTop, safeBottom] proportionally")
    func railWithSlackGrowsItsPodsProportionally() throws {
        let (store, isolated, suite) = makeIsolatedStore("fill")
        defer { isolated.removePersistentDomain(forName: suite) }

        // Contiguous top-to-bottom layout (0.02...0.98 with <= 0.028 inter-cluster gaps)
        // opts into proportional full-rail fill across [safeTop, safeBottom].
        mount([
            ("music", 0.02, 0.34),
            ("shelf", 0.38, 0.30),
            ("terminal", 0.70, 0.28)
        ], on: store)

        let totalHeight = 900.0
        let layout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        #expect(layout.count == 3)
        let top = try #require(layout.first(where: { $0.pod.id == "music" }))
        let middle = try #require(layout.first(where: { $0.pod.id == "shelf" }))
        let bottom = try #require(layout.first(where: { $0.pod.id == "terminal" }))

        // Consecutive pods are separated by the standard 8pt cluster gap.
        #expect(abs((middle.startY - (top.startY + top.spanH)) - 8.0) < 0.6)
        #expect(abs((bottom.startY - (middle.startY + middle.spanH)) - 8.0) < 0.6)

        // The whole usable rail is spent: flush to safeTop (16pt) and safeBottom (totalHeight - 16pt).
        #expect(abs(top.startY - 16.0) < 0.6)
        #expect(abs((bottom.startY + bottom.spanH) - (totalHeight - 16.0)) < 0.6)

        // Grown in proportion to the sculpted lengths, so the short panel is
        // still the short panel.
        let sculptedRatio = (0.34 * totalHeight) / (0.30 * totalHeight)
        #expect(abs(top.spanH / middle.spanH - sculptedRatio) < 0.02)
        #expect(bottom.spanH < middle.spanH)
        #expect(top.spanH >= 0.34 * totalHeight - 0.5)

        // Verify autoLayoutAll() also produces a contiguous [0.02...0.98] full-fill rail.
        store.overriddenScreenHeight = 900.0
        store.autoLayoutAll()
        let autoLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        #expect(autoLayout.count == 3)
        #expect(abs(autoLayout[0].startY - 16.0) < 0.6)
        #expect(abs((autoLayout[2].startY + autoLayout[2].spanH) - (totalHeight - 16.0)) < 0.6)
    }

    @Test("WYSIWYG: sculpted top, middle, and bottom whitespace survives exiting Sculptor Mode")
    func sculptedWhitespaceSurvivesExitingSculptorMode() throws {
        let (store, isolated, suite) = makeIsolatedStore("wysiwyg_gaps")
        defer { isolated.removePersistentDomain(forName: suite) }

        mount([
            ("music", 0.12, 0.18),
            ("shelf", 0.44, 0.16),
            ("terminal", 0.72, 0.14)
        ], on: store)

        let totalHeight = 900.0
        store.setLiveRailEditingMode(true)
        let sculptLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        #expect(sculptLayout.count == 3)

        // Exit Sculptor Mode -> Normal Mode must preserve top, middle, and bottom whitespace!
        store.setLiveRailEditingMode(false)
        let normalLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        #expect(normalLayout.count == 3)

        let top = try #require(normalLayout.first(where: { $0.pod.id == "music" }))
        let middle = try #require(normalLayout.first(where: { $0.pod.id == "shelf" }))
        let bottom = try #require(normalLayout.first(where: { $0.pod.id == "terminal" }))

        // Top whitespace preserved (0.12 * 900 = 108pt, NOT pulled up to 16pt)
        #expect(abs(top.startY - 0.12 * totalHeight) < 0.6)
        #expect(abs(top.spanH - 0.18 * totalHeight) < 0.6)
        // Middle gaps preserved (> 90pt between pods)
        #expect(middle.startY - (top.startY + top.spanH) > 90.0)
        #expect(bottom.startY - (middle.startY + middle.spanH) > 90.0)
        // Bottom whitespace preserved (ends at 0.86 * 900 = 774pt, NOT stretched to 884pt)
        #expect((totalHeight - 16.0) - (bottom.startY + bottom.spanH) > 90.0)
    }

    @Test("Edge-snap sentinels: top-snapped (<= 0.022) and bottom-snapped (>= 0.978) pods stay flush to safeTop and safeBottom while preserving middle gap")
    func edgeSnapSentinelsStayFlushWithMiddleGap() throws {
        let (store, isolated, suite) = makeIsolatedStore("edge_snap")
        defer { isolated.removePersistentDomain(forName: suite) }

        mount([
            ("music", 0.02, 0.20),
            ("terminal", 0.78, 0.20)
        ], on: store)

        let totalHeight = 900.0
        let layout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        #expect(layout.count == 2)

        let top = try #require(layout.first(where: { $0.pod.id == "music" }))
        let bottom = try #require(layout.first(where: { $0.pod.id == "terminal" }))

        #expect(abs(top.startY - 16.0) < 0.6, "Top-snapped pod (<= 0.022) must sit flush to safeTop")
        #expect(abs(top.spanH - 180.0) < 0.6)
        #expect(abs((bottom.startY + bottom.spanH) - (totalHeight - 16.0)) < 0.6, "Bottom-snapped pod (>= 0.978) must sit flush to safeBottom")
        #expect(abs(bottom.spanH - 180.0) < 0.6)
        #expect(bottom.startY - (top.startY + top.spanH) > 450.0, "Middle gap must be preserved between top-snapped and bottom-snapped pods")
    }

    @Test("reorderCluster moves Major Stacks and standalone pods monotonically in pods array and [0.018...0.982], and moveMajorGroup reaches top/bottom snap")
    func reorderClusterAndMoveMajorGroupReachSnapSentinels() throws {
        let (store, isolated, suite) = makeIsolatedStore("reorder_cluster")
        defer { isolated.removePersistentDomain(forName: suite) }

        mount([
            ("vitals", 0.02, 0.22),
            ("shelf", 0.25, 0.18),
            ("clipboard", 0.44, 0.18),
            ("notes", 0.64, 0.24)
        ], on: store)
        if let sIdx = store.pods.firstIndex(where: { $0.id == "shelf" }),
           let cIdx = store.pods.firstIndex(where: { $0.id == "clipboard" }) {
            store.pods[sIdx].majorGroupId = "stack_a"
            store.pods[cIdx].majorGroupId = "stack_a"
        }
        store.invalidateLayoutCache()

        // Move Major Stack ("shelf" + "clipboard") after "notes"
        store.reorderCluster(anchorPodId: "shelf", beforeOrAfterTargetPodId: "notes", placeAfter: true)

        let leftOrder = store.pods.filter { $0.edge == .left && $0.isEnabled }
        #expect(leftOrder.map(\.id) == ["vitals", "notes", "shelf", "clipboard"])
        for i in 0..<leftOrder.count {
            #expect(leftOrder[i].range.start >= 0.0179)
            #expect(leftOrder[i].range.end <= 0.9825)
            if i > 0 {
                #expect(leftOrder[i].range.start > leftOrder[i - 1].range.start)
            }
        }

        // Move Major Stack to bottom edge -> reaches >= 0.978 bottom snap sentinel
        store.moveMajorGroup(groupId: "stack_a", on: .left, newStartRatio: 1.0)
        let stackEnd = store.pods
            .filter { $0.majorGroupId == "stack_a" }
            .map(\.range.end)
            .max() ?? 0.0
        #expect(stackEnd >= 0.978, "moveMajorGroup must allow reaching bottom edge-snap (>= 0.978)")

        // Move Major Stack to top edge -> reaches <= 0.022 top snap sentinel
        store.moveMajorGroup(groupId: "stack_a", on: .left, newStartRatio: 0.0)
        let stackStart = store.pods
            .filter { $0.majorGroupId == "stack_a" }
            .map(\.range.start)
            .min() ?? 1.0
        #expect(stackStart <= 0.022, "moveMajorGroup must allow reaching top edge-snap (<= 0.022)")
    }

    @Test("sculptResizeCluster delivers 1:1 visual resizing on crowded 13-inch MacBook Air rails and uncrowded rails")
    func sculptResizeClusterWorksOnCrowdedAndUncrowdedRails() throws {
        let (store, isolated, suite) = makeIsolatedStore("sculpt_resize")
        defer { isolated.removePersistentDomain(forName: suite) }

        // Simulate crowded 13" MacBook Air (750pt height) with 4 pods exceeding netAvailable
        store.isDynamicBreathingEnabled = true
        store.overriddenScreenHeight = 750.0
        mount([
            ("vitals", 0.02, 0.28),
            ("shelf", 0.31, 0.24),
            ("clipboard", 0.56, 0.22),
            ("notes", 0.79, 0.20)
        ], on: store)
        store.setLiveRailEditingMode(true)

        let totalHeight = 750.0
        let before = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let vitalsBefore = try #require(before.first(where: { $0.pod.id == "vitals" }))

        // 1. Grow vitals by +35pt on the crowded rail (within sibling floor budget) ->
        // must NOT be swallowed by `scale = netAvailable / sumStandard`, hitting exact 1:1 height!
        let targetSpan = vitalsBefore.spanH + 35.0
        store.sculptResizeCluster(anchorPodId: "vitals", desiredVisualSpan: targetSpan, totalHeight: totalHeight)

        let afterGrow = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let vitalsAfterGrow = try #require(afterGrow.first(where: { $0.pod.id == "vitals" }))
        #expect(abs(vitalsAfterGrow.spanH - targetSpan) < 0.6, "Growing a pod on a crowded rail must achieve exact 1:1 visual height")

        // Verify zero overlap, sibling floors preserved, and bottom within safeBottom
        for i in 0..<afterGrow.count {
            let floor = store.standaloneMinimumRailHeight(for: afterGrow[i].pod.id)
            #expect(afterGrow[i].spanH >= floor - 0.5)
            if i > 0 {
                #expect(afterGrow[i].startY >= afterGrow[i - 1].startY + afterGrow[i - 1].spanH - 0.01)
            }
        }
        let lastAfterGrow = try #require(afterGrow.last)
        #expect(lastAfterGrow.startY + lastAfterGrow.spanH <= totalHeight - 15.0)

        // 2. Shrink vitals back down by -40pt -> exact 1:1 shrink
        let shrinkTarget = vitalsAfterGrow.spanH - 40.0
        store.sculptResizeCluster(anchorPodId: "vitals", desiredVisualSpan: shrinkTarget, totalHeight: totalHeight)
        let afterShrink = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let vitalsAfterShrink = try #require(afterShrink.first(where: { $0.pod.id == "vitals" }))
        #expect(abs(vitalsAfterShrink.spanH - shrinkTarget) < 0.6)

        // 3. Uncrowded rail with a Major Stack: resizing stack hits exact desired span and preserves gap to standalone pod
        mount([
            ("vitals", 0.05, 0.16),
            ("shelf", 0.45, 0.14),
            ("clipboard", 0.60, 0.14)
        ], on: store)
        if let sIdx = store.pods.firstIndex(where: { $0.id == "shelf" }),
           let cIdx = store.pods.firstIndex(where: { $0.id == "clipboard" }) {
            store.pods[sIdx].majorGroupId = "stack_resize"
            store.pods[cIdx].majorGroupId = "stack_resize"
        }
        store.invalidateLayoutCache()
        store.sculptResizeCluster(anchorPodId: "shelf", desiredVisualSpan: 310.0, totalHeight: 900.0)
        let uncrowded = store.resolvedPhysicalLayout(for: .left, totalHeight: 900.0)
        let stackShelf = try #require(uncrowded.first(where: { $0.pod.id == "shelf" }))
        let vitalsUncrowded = try #require(uncrowded.first(where: { $0.pod.id == "vitals" }))
        #expect(abs(stackShelf.drawerSpanH - 310.0) < 1.0)
        #expect(stackShelf.drawerStartY - (vitalsUncrowded.startY + vitalsUncrowded.spanH) > 100.0, "Uncrowded resize must preserve free gap")
    }

    @Test("Pre-sculpt session snapshot tracks changes and reverts pods cleanly")
    func preSculptSessionRevertRestoresExactPods() throws {
        let (store, isolated, suite) = makeIsolatedStore("sculpt_revert")
        defer { isolated.removePersistentDomain(forName: suite) }

        let originalPods = store.pods
        #expect(!store.canRevertSculptSession)

        store.setLiveRailEditingMode(true)
        #expect(!store.canRevertSculptSession, "Unmodified sculpt session has nothing to revert")

        // Mutate layout inside Sculptor Mode
        store.togglePodEnabled(id: "vitals")
        #expect(store.canRevertSculptSession)
        #expect(store.pods != originalPods)

        let revBefore = store.layoutRevision
        store.revertSculptSession()
        #expect(store.pods == originalPods)
        #expect(!store.canRevertSculptSession)
        #expect(store.layoutRevision > revBefore)

        // Exiting Sculptor Mode clears snapshot
        store.togglePodEnabled(id: "vitals")
        #expect(store.canRevertSculptSession)
        store.setLiveRailEditingMode(false)
        #expect(!store.canRevertSculptSession)
    }

    @Test("A lone pod keeps the length it was sculpted at")
    func lonePodKeepsItsSculptedLength() throws {
        let (store, isolated, suite) = makeIsolatedStore("lone")
        defer { isolated.removePersistentDomain(forName: suite) }

        mount([("music", 0.40, 0.20)], on: store)

        let totalHeight = 900.0
        let layout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let music = try #require(layout.first(where: { $0.pod.id == "music" }))
        #expect(abs(music.startY - 0.40 * totalHeight) < 0.6)
        #expect(abs(music.spanH - 0.20 * totalHeight) < 0.6)
    }

    @Test("Sculpting is exempt: hand-placed gaps stay put while the sculptor is open")
    func sculptingKeepsHandPlacedGaps() throws {
        let (store, isolated, suite) = makeIsolatedStore("sculpt")
        defer { isolated.removePersistentDomain(forName: suite) }

        mount([
            ("vitals", 0.10, 0.20),
            ("shelf", 0.50, 0.16),
            ("music", 0.80, 0.12)
        ], on: store)
        store.setLiveRailEditingMode(true)

        let totalHeight = 900.0
        let layout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let shelf = try #require(layout.first(where: { $0.pod.id == "shelf" }))
        let music = try #require(layout.first(where: { $0.pod.id == "music" }))
        #expect(
            music.startY - (shelf.startY + shelf.spanH) > 40.0,
            "the sculptor must show the gap exactly as it was hand-placed"
        )
        #expect(abs(music.startY - 0.80 * totalHeight) < 0.6)
    }
}
