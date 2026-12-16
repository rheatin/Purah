// Tests/PurahCoreTests/RailFillAndChipCapacityTests.swift
import Testing
import Foundation
import PurahCore
@testable import PurahUI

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

    @Test("Sculptor full-track resize maps [0.02...0.98] so Left and Right rails share identical top (16pt) and bottom (totalHeight-16pt) bounds after exiting Sculptor")
    func sculptorFullTrackResizeMatchesOppositeRailAfterExit() throws {
        let (store, isolated, suite) = makeIsolatedStore("sculptor_full_match")
        defer { isolated.removePersistentDomain(forName: suite) }

        let totalHeight = 1082.0
        store.overriddenScreenHeight = totalHeight

        // Configure exact Left (Vitals + 3-pod Stack) and Right (2-pod Stack + AI + 3-pod Stack) topology
        for idx in store.pods.indices {
            store.pods[idx].isEnabled = false
            store.pods[idx].majorGroupId = nil
            store.pods[idx].pageIndex = 0
        }
        func configure(_ id: String, edge: MountEdge, start: Double, length: Double, group: String? = nil) {
            guard let idx = store.pods.firstIndex(where: { $0.id == id }) else {
                Issue.record("Missing pod \(id)")
                return
            }
            store.pods[idx].isEnabled = true
            store.pods[idx].edge = edge
            store.pods[idx].range = NormalizedRange(start: start, length: length)
            store.pods[idx].majorGroupId = group
        }

        // Left rail: 279pt Vitals + 707pt 3-pod Stack (279 + 8 + 707 = 994pt == Sculptor track on 1082pt)
        let subGapNorm = 3.0 / totalHeight
        let leftStackSubLen = (707.0 - 6.0) / 3.0 / totalHeight
        let leftVitalsLen = 279.0 / totalHeight
        let leftStackStart = 0.02 + leftVitalsLen + (8.0 / totalHeight)
        configure("vitals", edge: .left, start: 0.02, length: leftVitalsLen)
        configure("shelf", edge: .left, start: leftStackStart, length: leftStackSubLen, group: "major_left_default")
        configure("clipboard", edge: .left, start: leftStackStart + leftStackSubLen + subGapNorm, length: leftStackSubLen, group: "major_left_default")
        configure("notes", edge: .left, start: leftStackStart + 2 * (leftStackSubLen + subGapNorm), length: leftStackSubLen, group: "major_left_default")

        // Right rail: 290pt 2-pod Stack + 277pt AI + 410pt 3-pod Stack (290 + 277 + 410 + 16 = 993pt)
        let rightTopSubLen = (290.0 - 3.0) / 2.0 / totalHeight
        let rightAiLen = 277.0 / totalHeight
        let rightBotSubLen = (410.0 - 6.0) / 3.0 / totalHeight
        let rAiStart = 0.02 + (290.0 + 8.0) / totalHeight
        let rBotStart = rAiStart + rightAiLen + (8.0 / totalHeight)
        configure("calendar", edge: .right, start: 0.02, length: rightTopSubLen, group: "major_right_top")
        configure("todo", edge: .right, start: 0.02 + rightTopSubLen + subGapNorm, length: rightTopSubLen, group: "major_right_top")
        configure("ai", edge: .right, start: rAiStart, length: rightAiLen)
        configure("terminal", edge: .right, start: rBotStart, length: rightBotSubLen, group: "major_right_bottom")
        configure("music", edge: .right, start: rBotStart + rightBotSubLen + subGapNorm, length: rightBotSubLen, group: "major_right_bottom")
        configure("scripts", edge: .right, start: rBotStart + 2 * (rightBotSubLen + subGapNorm), length: rightBotSubLen, group: "major_right_bottom")
        store.invalidateLayoutCache()

        // Enter Live Rail Sculptor and resize Vitals on Left (279pt) and AI on Right (277pt)
        store.setLiveRailEditingMode(true)
        store.sculptResizeCluster(anchorPodId: "vitals", desiredVisualSpan: 279.0, totalHeight: totalHeight)
        store.sculptResizeCluster(anchorPodId: "ai", desiredVisualSpan: 277.0, totalHeight: totalHeight)

        // Inside Sculptor: 1:1 visual heights preserved and track fills [72, 1066]
        let leftSculpt = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let leftSculptVitals = try #require(leftSculpt.first(where: { $0.pod.id == "vitals" }))
        let leftSculptStack = try #require(leftSculpt.first(where: { $0.pod.id == "shelf" }))
        #expect(abs(leftSculptVitals.startY - 72.0) < 0.6)
        #expect(abs(leftSculptVitals.spanH - 279.0) < 0.6)
        #expect(abs(leftSculptStack.drawerSpanH - 707.0) < 0.6)
        #expect(abs((leftSculptStack.drawerStartY + leftSculptStack.drawerSpanH) - (totalHeight - 16.0)) < 0.6)

        // Persisted normalized ranges span [0.02 ... 0.98] cleanly
        let persistedLeft = store.pods
            .filter { $0.edge == .left && $0.isEnabled }
            .sorted { $0.range.start < $1.range.start }
        #expect((persistedLeft.first?.range.start ?? 1.0) <= 0.022)
        #expect((persistedLeft.map(\.range.end).max() ?? 0.0) >= 0.978)

        // Exit Sculptor Mode -> BOTH Left and Right rails must align identically to [16.0 ... 1066.0]
        store.setLiveRailEditingMode(false)
        let leftNormal = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let rightNormal = store.resolvedPhysicalLayout(for: .right, totalHeight: totalHeight)

        let leftTop = try #require(leftNormal.first).startY
        let leftLast = try #require(leftNormal.last)
        let leftBottom = leftLast.startY + leftLast.spanH
        let rightTop = try #require(rightNormal.first).startY
        let rightLast = try #require(rightNormal.last)
        let rightBottom = rightLast.startY + rightLast.spanH

        #expect(abs(leftTop - 16.0) < 0.6)
        #expect(abs(rightTop - 16.0) < 0.6)
        #expect(abs(leftBottom - (totalHeight - 16.0)) < 0.6)
        #expect(abs(rightBottom - (totalHeight - 16.0)) < 0.6)
        #expect(abs(leftBottom - rightBottom) < 0.6)
    }

    @Test("SculptMagneticSnapEngine .topEdge + .neighborKiss avoids 56pt phantom gap on exiting Sculptor and allows bottom kiss >= 0.978")
    func magneticSnapTopEdgeAndNeighborKissAvoidsPhantomGap() throws {
        let (store, isolated, suite) = makeIsolatedStore("magnetic_kiss_gap")
        defer { isolated.removePersistentDomain(forName: suite) }

        let totalHeight = 1082.0
        let safeTop = 72.0
        let safeBottom = totalHeight - 16.0 // 1066.0
        store.overriddenScreenHeight = totalHeight

        let topSpan = 279.0
        let topNormSpan = topSpan / totalHeight
        let secondSpan = 200.0
        let secondNormSpan = secondSpan / totalHeight

        // Mount pod A at .topEdge (0.018) and pod B initially below
        mount([
            ("vitals", 0.018, topNormSpan),
            ("notes", 0.55, secondNormSpan)
        ], on: store, edge: .left)
        store.setLiveRailEditingMode(true)

        let sculptBefore = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let vitalsItem = try #require(sculptBefore.first(where: { $0.pod.id == "vitals" }))
        let vitalsCluster = SculptRailCluster(id: "vitals", groupId: nil, items: [vitalsItem])

        // Drag notes immediately below top-snapped vitals (y = 72 + 279 + 8 = 359)
        let kissSnap = SculptMagneticSnapEngine.resolve(
            proposedTopY: vitalsItem.startY + vitalsItem.spanH + 6.0,
            spanH: secondSpan,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: [vitalsCluster],
            isStackHovering: false
        )
        if case .neighborKiss(let cid, _) = kissSnap.kind {
            #expect(cid == "vitals")
        } else {
            Issue.record("Expected neighborKiss below top-snapped vitals, got \(kissSnap.kind)")
        }

        let notesStart = SculptMagneticSnapEngine.normalizedStart(
            for: kissSnap,
            totalNormSpan: secondNormSpan,
            safeHeight: totalHeight,
            safeTop: safeTop,
            safeBottom: safeBottom
        )
        let vitalsEnd = vitalsItem.pod.range.end
        #expect((notesStart - vitalsEnd) <= 0.028, "Normalized gap after kissing a .topEdge cluster must stay <= 0.028 (never 56pt)")

        store.updatePodRange(id: "notes", newRange: NormalizedRange(start: notesStart, length: secondNormSpan))

        // Exit Sculptor -> Normal Mode must NOT introduce a 56pt phantom gap between vitals and notes
        store.setLiveRailEditingMode(false)
        let normalLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let normalVitals = try #require(normalLayout.first(where: { $0.pod.id == "vitals" }))
        let normalNotes = try #require(normalLayout.first(where: { $0.pod.id == "notes" }))
        let visualGap = normalNotes.startY - (normalVitals.startY + normalVitals.spanH)
        #expect(visualGap >= 7.5 && visualGap < 16.0, "Expected ~8-12pt gap on exiting Sculptor, got \(visualGap)pt")

        // Verify .neighborKiss near bottom can reach >= 0.978 (not artificially capped at 0.976)
        let anchorPod = SlotPod(
            id: "shelf",
            name: "Shelf",
            systemIcon: "tray.fill",
            edge: .left,
            range: NormalizedRange(start: 0.50, length: 0.27), // ends at 0.77
            ambientStyle: .ghostDot,
            preferredZone: .goldenAction,
            ergonomicWeight: 30,
            minLength: 0.05
        )
        let anchorItem = ResolvedPodLayoutItem(
            pod: anchorPod,
            startY: 0.50 * totalHeight,
            spanH: 0.27 * totalHeight,
            drawerStartY: 0.50 * totalHeight,
            drawerSpanH: 0.27 * totalHeight,
            majorGroupId: nil
        )
        let anchorCluster = SculptRailCluster(id: "shelf", groupId: nil, items: [anchorItem])
        let bottomKissNormSpan = 0.202 // 0.77 + 0.008 + 0.202 = 0.980 >= 0.978
        let bottomKissSpan = bottomKissNormSpan * totalHeight
        let bottomKissSnap = SculptMagneticSnapEngine.resolve(
            proposedTopY: anchorItem.startY + anchorItem.spanH + 8.0,
            spanH: bottomKissSpan,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: [anchorCluster],
            isStackHovering: false
        )
        let bottomKissStart = SculptMagneticSnapEngine.normalizedStart(
            for: bottomKissSnap,
            totalNormSpan: bottomKissNormSpan,
            safeHeight: totalHeight,
            safeTop: safeTop,
            safeBottom: safeBottom
        )
        #expect((bottomKissStart + bottomKissNormSpan) >= 0.978)
    }

    @Test("Self-healing: already-saved Sculptor-full Left rail (0.02...0.9387) stretches cleanly to 1066pt outside Sculptor, while short top-anchored rail stays short")
    func alreadySavedSculptorFullRailSelfHealsWhileShortTopAnchoredRailStaysShort() throws {
        let (store, isolated, suite) = makeIsolatedStore("self_heal_sculptor_full")
        defer { isolated.removePersistentDomain(forName: suite) }

        let totalHeight = 1082.0
        store.overriddenScreenHeight = totalHeight

        // 1. Persisted pre-fix Left rail: 279pt Vitals + 707pt 3-pod Stack packed from 0.02 -> ends at ~0.9387 < 0.978
        let subGapNorm = 3.0 / totalHeight
        let vitalsLen = 279.0 / totalHeight
        let stackSubLen = (707.0 - 6.0) / 3.0 / totalHeight
        let stackStart = 0.02 + vitalsLen + (8.0 / totalHeight)

        mount([
            ("vitals", 0.02, vitalsLen),
            ("shelf", stackStart, stackSubLen),
            ("clipboard", stackStart + stackSubLen + subGapNorm, stackSubLen),
            ("notes", stackStart + 2 * (stackSubLen + subGapNorm), stackSubLen)
        ], on: store, edge: .left)
        for id in ["shelf", "clipboard", "notes"] {
            if let idx = store.pods.firstIndex(where: { $0.id == id }) {
                store.pods[idx].majorGroupId = "major_left_default"
            }
        }
        store.invalidateLayoutCache()

        let persistedLastEnd = store.pods
            .filter { $0.edge == .left && $0.isEnabled }
            .map(\.range.end)
            .max() ?? 0.0
        #expect(persistedLastEnd > 0.93 && persistedLastEnd < 0.945)

        let healedLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let healedFirst = try #require(healedLayout.first)
        let healedLast = try #require(healedLayout.last)
        #expect(abs(healedFirst.startY - 16.0) < 0.6)
        #expect(abs((healedLast.startY + healedLast.spanH) - (totalHeight - 16.0)) < 0.6)

        // 2. Intentional short top-anchored rail (200pt + 200pt on 1082pt) must NOT auto-fill
        let shortLen = 200.0 / totalHeight
        mount([
            ("vitals", 0.02, shortLen),
            ("notes", 0.02 + shortLen + (8.0 / totalHeight), shortLen)
        ], on: store, edge: .left)

        let shortLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let shortFirst = try #require(shortLayout.first)
        let shortLast = try #require(shortLayout.last)
        #expect(abs(shortFirst.startY - 16.0) < 0.6)
        #expect(abs(shortFirst.spanH - 200.0) < 0.6)
        #expect(abs(shortLast.spanH - 200.0) < 0.6)
        #expect((shortLast.startY + shortLast.spanH) < 460.0, "Short top-anchored rail must stay short instead of stretching to 1066pt")
    }
}
