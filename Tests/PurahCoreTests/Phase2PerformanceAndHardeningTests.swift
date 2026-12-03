// Tests/PurahCoreTests/Phase2PerformanceAndHardeningTests.swift
import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
@testable import PurahApp
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 2 Performance & Hardening", .serialized)
@MainActor
struct Phase2PerformanceAndHardeningTests {

    private func makeTempDirectory(_ prefix: String) -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func colorMatches(_ actual: NSColor?, _ expected: NSColor, tolerance: CGFloat = 0.02) -> Bool {
        guard let actual = actual?.usingColorSpace(.sRGB),
              let expected = expected.usingColorSpace(.sRGB) else { return false }
        return abs(actual.redComponent - expected.redComponent) <= tolerance
            && abs(actual.greenComponent - expected.greenComponent) <= tolerance
            && abs(actual.blueComponent - expected.blueComponent) <= tolerance
            && abs(actual.alphaComponent - expected.alphaComponent) <= tolerance
    }

    // MARK: - AI path containment

    @Test("AIAssistantService.isPathPermitted rejects traversal, sibling prefixes, and symlink escapes")
    func testAIPathPermittedRejectsTraversalAndSymlinkEscape() throws {
        let temp = makeTempDirectory("purah_ai_path")
        defer { try? FileManager.default.removeItem(at: temp) }

        let allowedRoot = temp.appendingPathComponent("allowed", isDirectory: true)
        let outsideRoot = temp.appendingPathComponent("outside", isDirectory: true)
        let siblingRoot = temp.appendingPathComponent("allowed_sibling", isDirectory: true)
        try FileManager.default.createDirectory(at: allowedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingRoot, withIntermediateDirectories: true)

        let insideFile = allowedRoot.appendingPathComponent("inside.txt")
        let outsideFile = outsideRoot.appendingPathComponent("secret.txt")
        let siblingFile = siblingRoot.appendingPathComponent("secret.txt")
        try Data("ok".utf8).write(to: insideFile)
        try Data("no".utf8).write(to: outsideFile)
        try Data("no".utf8).write(to: siblingFile)

        #expect(AIAssistantService.isPathPermitted(insideFile.path, allowedPaths: [allowedRoot.path]))
        #expect(AIAssistantService.isPathPermitted(insideFile.path, allowedPaths: nil))
        #expect(!AIAssistantService.isPathPermitted(outsideFile.path, allowedPaths: [allowedRoot.path]))
        #expect(!AIAssistantService.isPathPermitted(siblingFile.path, allowedPaths: [allowedRoot.path]))

        // `../` traversal out of the allowed root must not become permitted.
        let traversalPath = allowedRoot
            .appendingPathComponent("..", isDirectory: true)
            .appendingPathComponent("outside", isDirectory: true)
            .appendingPathComponent("secret.txt")
            .path
        #expect(!AIAssistantService.isPathPermitted(traversalPath, allowedPaths: [allowedRoot.path]))

        // A symlink inside the allowed root that points outside must resolve to
        // the outside target and be rejected.
        let link = allowedRoot.appendingPathComponent("escape", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideRoot)
        let throughLink = link.appendingPathComponent("secret.txt").path
        #expect(!AIAssistantService.isPathPermitted(throughLink, allowedPaths: [allowedRoot.path]))

        // Empty / whitespace-only roots must not canonicalize to the working
        // directory and authorize everything under it.
        #expect(!AIAssistantService.isPathPermitted(insideFile.path, allowedPaths: [""]))
        #expect(!AIAssistantService.isPathPermitted(insideFile.path, allowedPaths: ["   "]))
    }

    // MARK: - Repository asset deletion safety

    @Test("Disk repository refuses sibling-prefix paths and keeps assets shared with a favorite")
    func testDiskRepositorySiblingPrefixAndRetainedSharedAsset() throws {
        let temp = makeTempDirectory("purah_disk_hardening")
        defer { try? FileManager.default.removeItem(at: temp) }

        let storage = PurahPluginFileStorage(pluginId: "phase2-disk", customBaseDirectory: temp)
        let repo = PurahDiskRepository<MockAssetItem>(
            pluginId: "phase2-disk",
            customStorage: storage,
            retentionPeriod: .never,
            diskQuota: .mb500
        )

        // Sibling directory shares the root path prefix but is not a child.
        let siblingDirectory = temp.appendingPathComponent(
            storage.rootDirectory.lastPathComponent + "_sibling",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: siblingDirectory, withIntermediateDirectories: true)
        let siblingFile = siblingDirectory.appendingPathComponent("outside.bin")
        try Data(repeating: 0x41, count: 64).write(to: siblingFile)

        let siblingItem = MockAssetItem(
            id: "sibling-expired",
            timestamp: Date().addingTimeInterval(-7200),
            isFavorite: false,
            assetPaths: [siblingFile.path]
        )
        repo.append(siblingItem)
        let removedSibling = repo.cleanExpired(retention: .oneHour, now: Date())
        #expect(removedSibling == 1)
        #expect(FileManager.default.fileExists(atPath: siblingFile.path),
                "A sibling path must never be unlinked by a repository rooted elsewhere")

        // A favorite and an expired row reference the same asset: expiration of
        // the latter must not delete the file the former still needs.
        let sharedFile = storage.assetsDirectory.appendingPathComponent("shared.bin")
        try Data(repeating: 0x42, count: 64).write(to: sharedFile)
        let favorite = MockAssetItem(
            id: "favorite",
            timestamp: Date().addingTimeInterval(-7200),
            isFavorite: true,
            assetPaths: [sharedFile.path]
        )
        let expired = MockAssetItem(
            id: "expired",
            timestamp: Date().addingTimeInterval(-7200),
            isFavorite: false,
            assetPaths: [sharedFile.path]
        )
        repo.append(favorite)
        repo.append(expired)
        let removedShared = repo.cleanExpired(retention: .oneHour, now: Date())
        #expect(removedShared == 1)
        #expect(repo.items.contains { $0.id == "favorite" })
        #expect(FileManager.default.fileExists(atPath: sharedFile.path),
                "An asset referenced by a retained favorite must survive expiration cleanup")
    }

    // MARK: - Backup redaction

    @Test("Backup export redacts MCP server configuration case-insensitively unless secrets are requested")
    func testBackupRedactsMCPServersWhenSecretsExcluded() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("phase2_backup"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let mcpKey = "purah.plugin.ai.MCPServers"
        defaults.set("{\"server\":{\"envJSON\":\"TOKEN=secret\"}}", forKey: mcpKey)
        defaults.set(14.0, forKey: "purah.railBarWidth")

        let redactedData = try PurahConfigBackupManager.exportBackupData(
            from: store,
            defaults: defaults,
            includeSecrets: false
        )
        let redacted = try decodeBackup(redactedData)
        #expect(redacted.settings[mcpKey] == nil)
        #expect(redacted.settings["purah.railBarWidth"] != nil)

        let fullData = try PurahConfigBackupManager.exportBackupData(
            from: store,
            defaults: defaults,
            includeSecrets: true
        )
        let full = try decodeBackup(fullData)
        #expect(full.settings[mcpKey] != nil)
    }

    private func decodeBackup(_ data: Data) throws -> PurahConfigurationBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PurahConfigurationBackup.self, from: data)
    }

    // MARK: - Decomposed policy hardening

    @Test("Decomposed policy clamps negative spacing and huge finite spans without trapping")
    func testDecomposedPolicyNegativeSpacingAndHugeSpan() throws {
        let negative = PurahDecomposedPolicy(
            maxRailItems: 4,
            minChipHeight: 40.0,
            maxChipHeight: 185.0,
            spacing: -25.0,
            overflowStrategy: .smartFold
        )
        #expect(negative.spacing == 0.0)
        let normalLayout = negative.resolveLayout(
            spanHeight: 240.0,
            rawCount: 10,
            isDynamicAccordion: false
        )
        #expect(normalLayout.count >= 1)
        #expect(normalLayout.spacing == 0.0)

        // `Int(capacity)` used to trap when a finite span overflowed Int.
        let hugeLayout = negative.resolveLayout(
            spanHeight: CGFloat.greatestFiniteMagnitude,
            rawCount: 5,
            isDynamicAccordion: false
        )
        #expect(hugeLayout.count == 4)
        #expect(hugeLayout.maxAllowed == 4)

        let json = Data(#"{"maxRailItems":4,"minChipHeight":40,"maxChipHeight":185,"spacing":-9,"overflowStrategy":"smartFold"}"#.utf8)
        let decoded = try JSONDecoder().decode(PurahDecomposedPolicy.self, from: json)
        #expect(decoded.spacing == 0.0)
        let decodedLayout = decoded.resolveLayout(
            spanHeight: 200.0,
            rawCount: 8,
            isDynamicAccordion: false
        )
        #expect(decodedLayout.spacing == 0.0)
        #expect(decodedLayout.count >= 1)
    }

    // MARK: - Merged overview hit-test

    @Test("RailSpatialEngine routes a merged overview hit to the +N More chip, not a hidden sibling")
    func testMergedOverviewHitTestReturnsOverviewChip() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("phase2_overview_hit"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.loadPersistentState()

        let state = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "phase2_calendar_\(UUID().uuidString)"))
        state.overflowStrategy = .smartFold
        state.isDecomposed = true
        state.maxRailEvents = 4

        let now = Date()
        let spans: [(start: Double, duration: Double)] = [
            (-14400.0, 3600.0), (-7200.0, 3600.0), (900.0, 1800.0),
            (7200.0, 1800.0), (14400.0, 1800.0), (28800.0, 1800.0)
        ]
        var fixtureEvents: [CalendarEventItem] = []
        for (idx, span) in spans.enumerated() {
            fixtureEvents.append(CalendarEventItem(
                id: "evt_\(idx)",
                title: "Event \(idx)",
                startTime: now.addingTimeInterval(span.start),
                endTime: now.addingTimeInterval(span.start + span.duration)
            ))
        }
        state.events = fixtureEvents

        let plugin = CalendarPlugin(state: state)
        store.splitPodFromMajorGroup(id: "calendar")
        store.registerCapabilityProvider(plugin)
        plugin.onMount(store: store)
        // `mount` syncs real calendar data first (defaults without permission);
        // restore the fixture so the "+N More" chip is deterministic.
        state.events = fixtureEvents

        let pod = try #require(store.pods.first(where: { $0.id == "calendar" }))
        let item = ResolvedPodLayoutItem(pod: pod, startY: 100.0, spanH: 220.0, majorGroupId: nil)
        let moreId = "calendar_more_events"
        store.activeDrawerItemId = moreId

        // Anywhere in the merged overview is the overview chip.
        #expect(RailSpatialEngine.resolveSteppedSlotHit(
            for: item,
            windowY: CGFloat(item.startY) + 10.0,
            store: store,
            isBreathing: false
        ) == .subItem(moreId))
        #expect(RailSpatialEngine.resolveSteppedSlotHit(
            for: item,
            windowY: CGFloat(item.startY) + CGFloat(item.spanH) * 0.5,
            store: store,
            isBreathing: false
        ) == .subItem(moreId))
    }

    // MARK: - Screen-edge rebuild and pinned canvas

    @Test("Coordinator rebuild expands a rail whose pod is pinned")
    func testCoordinatorRebuildExpandsPinnedRail() throws {
        guard !NSScreen.screens.isEmpty else { return }
        let defaults = TestDefaults.make(TestDefaults.uniqueName("phase2_pinned_rail"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.isAlertMasterEnabled = false

        if !store.pods.contains(where: { $0.edge == .right && $0.isEnabled }),
           let idx = store.pods.firstIndex(where: { $0.isEnabled }) {
            store.pods[idx].edge = .right
            store.invalidateLayoutCache()
        }
        let rightPod = try #require(store.pods.first(where: { $0.edge == .right && $0.isEnabled }))
        store.togglePinItem(id: rightPod.id)
        #expect(store.hasPinnedItem(on: .right))

        let coordinator = ScreenEdgeCoordinator(store: store)
        coordinator.rebuildWindows()
        #expect(coordinator.isCanvasExpanded(for: .right),
                "A restored pinned drawer must not be clipped to the compact 28pt rail")
    }

    // MARK: - Numeric hardening

    @Test("SystemAudioLiveMonitor clamps infinite, NaN, and negative latency offsets")
    func testAudioLatencyOffsetClamp() {
        let monitor = SystemAudioLiveMonitor.shared
        defer { monitor.latencyOffsetMs = 0.0 }

        monitor.latencyOffsetMs = .infinity
        #expect(monitor.latencyOffsetMs == 0.0)
        monitor.latencyOffsetMs = .nan
        #expect(monitor.latencyOffsetMs == 0.0)
        monitor.latencyOffsetMs = -12.0
        #expect(monitor.latencyOffsetMs == 0.0)
        monitor.latencyOffsetMs = 9_999.0
        #expect(abs(monitor.latencyOffsetMs - (31 * 10.6)) < 0.001)
    }

    @Test("LaTeX renderer does not recurse past its depth guard")
    func testLaTeXDeepNestingGuard() {
        let source = String(repeating: "\\sqrt{", count: 400)
            + "x"
            + String(repeating: "}", count: 400)
        let rendered = LaTeXMathRenderer.convert(source)
        #expect(rendered.count < source.count)
    }

    // MARK: - QuickNotes UTF-16 alignment

    @Test("QuickNotes table styling uses UTF-16 offsets so emoji rows keep their pipe chrome")
    func testQuickNotesEmojiTableUTF16Alignment() {
        let table = "| Name | Value |\n| --- | --- |\n| 😀🎉 | **bold** |\n"
        let activeRow = "| 😀🎉 | **bold** |"
        let nsTable = table as NSString
        let rowRange = nsTable.range(of: activeRow)
        #expect(rowRange.location != NSNotFound)

        let storage = NSTextStorage(string: table)
        let accent = NSColor(srgbRed: 1.0, green: 0.0, blue: 0.6, alpha: 1.0)
        let selection = NSRange(location: rowRange.location + 1, length: 0)
        QuickNotesMarkdownHelper.styleAttributedString(
            storage,
            accentColor: accent,
            selectedRange: selection
        )

        #expect(storage.length == nsTable.length)
        let expectedPipeColor = accent.withAlphaComponent(0.75)
        let rowNSString = activeRow as NSString
        for offset in 0..<rowNSString.length where rowNSString.character(at: offset) == 0x7C {
            let color = storage.attribute(
                .foregroundColor,
                at: rowRange.location + offset,
                effectiveRange: nil
            ) as? NSColor
            #expect(colorMatches(color, expectedPipeColor),
                    "Pipe at UTF-16 offset \(offset) must keep its chrome across emoji scalars")
        }

        let parsed = QuickNotesMarkdownHelper.parseBlocks(
            in: table,
            selectedRange: selection
        )
        if let parsedTable = parsed.tables.first, parsedTable.rowsCells.indices.contains(2) {
            let rowCells = parsedTable.rowsCells[2]
            #expect(rowCells[0] == "😀🎉")
            #expect(rowCells[1] == "**bold**")
        }
    }

    // MARK: - Vitals fan-out isolation

    private final class ObservationCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    @Test("isAnyRailAlerting(on:) is edge-scoped and liveVitalsBreaches only invalidates on real changes")
    func testVitalsBreachIsolationAndEdgeTriggeredUpdates() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("phase2_vitals_isolation"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.isAlertMasterEnabled = true
        store.alertChannels = Set(AlertChannel.allCases)

        for idx in store.pods.indices {
            store.pods[idx].isEnabled = false
        }
        guard let vitalsIdx = store.pods.firstIndex(where: { $0.id == "vitals" }) else {
            Issue.record("Vitals pod missing from default layout")
            return
        }
        store.pods[vitalsIdx].isEnabled = true
        store.pods[vitalsIdx].edge = .left
        store.invalidateLayoutCache()

        store._vitalsEnabledMetrics = [.cpu]
        store._vitalsThresholds = VitalsColorThresholds(cpuDanger: 0.50)
        store._vitalsMetricsOverride = HardwareVitalsInfo(cpuUsage: 0.99)

        store.evaluateAlertDeliveries()
        #expect(store.liveVitalsBreaches.map(\.id) == ["vitals-cpu"])
        #expect(store.isAnyRailAlerting(on: .left))
        #expect(!store.isAnyRailAlerting(on: .right),
                "A breached pod on the left must not force the right rail to widen")

        // Feeding the same metrics twice must not re-publish a changed breach list.
        let counter = ObservationCounter()
        withObservationTracking {
            _ = store.liveVitalsBreaches
        } onChange: {
            counter.increment()
        }
        store.evaluateAlertDeliveries()
        store.evaluateAlertDeliveries()
        #expect(counter.value == 0)
        #expect(store.liveVitalsBreaches.map(\.id) == ["vitals-cpu"])

        // A real transition does publish, and clears the rail when resolved.
        withObservationTracking {
            _ = store.liveVitalsBreaches
        } onChange: {
            counter.increment()
        }
        store._vitalsMetricsOverride = HardwareVitalsInfo(cpuUsage: 0.10)
        store.evaluateAlertDeliveries()
        #expect(counter.value > 0)
        #expect(store.liveVitalsBreaches.isEmpty)
        #expect(!store.isAnyRailAlerting(on: .left))
    }

    // MARK: - Wave meter NSView safety

    @Test("WaveMeter layer views are click-through and survive Reduce Motion")
    func testWaveMeterClickThroughAndReduceMotion() {
        let track = MusicTrackInfo(
            title: "Phase 2",
            artist: "Tests",
            isPlaying: true,
            playbackProgress: 0.4,
            currentPositionSeconds: 40.0,
            durationSeconds: 120.0,
            lastUpdated: Date(),
            playbackRate: 1.0,
            waveformSamples: [0.2, 0.8, 0.4]
        )

        for reduceMotion in [false, true] {
            let neon = WaveMeterLayerNSView(frame: NSRect(x: 0, y: 0, width: 8, height: 80))
            neon.apply(
                mode: .neonVUTower,
                accentColor: .pink,
                progress: 0.4,
                duration: track.durationSeconds,
                playbackRate: track.playbackRate,
                isPlaying: true,
                isAnimated: true,
                reduceMotion: reduceMotion,
                isDark: true,
                width: 8.0,
                height: 80.0
            )
            #expect(neon.hitTest(NSPoint(x: 4, y: 40)) == nil,
                    "The ambient meter must pass clicks through to the rail")
            #expect(neon.isDisplayLinkRunning == false,
                    "No display link may run in the test environment or under Reduce Motion")
            neon.stop()
            #expect(neon.isDisplayLinkRunning == false)
            neon.viewDidMoveToWindow()
            #expect(neon.isDisplayLinkRunning == false,
                    "Detaching the view from its window must stop the display link")

            let aurora = WaveMeterLayerNSView(frame: NSRect(x: 0, y: 0, width: 8, height: 80))
            aurora.apply(
                mode: .auroraWave,
                accentColor: .pink,
                progress: 0.4,
                duration: track.durationSeconds,
                playbackRate: track.playbackRate,
                isPlaying: true,
                isAnimated: true,
                reduceMotion: reduceMotion,
                isDark: true,
                width: 8.0,
                height: 80.0
            )
            #expect(aurora.hitTest(NSPoint(x: 4, y: 40)) == nil)
            #expect(aurora.isDisplayLinkRunning == false)
            aurora.stop()
            #expect(aurora.isDisplayLinkRunning == false)
        }

        let smooth = SmoothProgressLayerNSView(frame: NSRect(x: 0, y: 0, width: 8, height: 80))
        #expect(smooth.isFlipped == true, "SmoothProgressLayerNSView must stay flipped so top-down coordinates match SwiftUI")
        smooth.apply(
            accentColor: .pink,
            progress: 0.2,
            duration: track.durationSeconds,
            playbackRate: track.playbackRate,
            isPlaying: true,
            reduceMotion: true,
            width: 8.0,
            height: 80.0
        )
        let earlyPlayheadY = smooth.playheadOriginY
        smooth.apply(
            accentColor: .pink,
            progress: 0.8,
            duration: track.durationSeconds,
            playbackRate: track.playbackRate,
            isPlaying: true,
            reduceMotion: true,
            width: 8.0,
            height: 80.0
        )
        let latePlayheadY = smooth.playheadOriginY
        #expect(latePlayheadY < earlyPlayheadY, "Smooth progress must grow strictly from bottom toward top")
        #expect(abs(smooth.fillLayerBoundsHeight - 80.0) < 0.01, "Repeated apply() must never distort transformed layer bounds")
        #expect(smooth.hitTest(NSPoint(x: 4, y: 40)) == nil)
        smooth.stop()
    }

    @Test("Neon VU tower is flipped and lays out blocks strictly from bottom to top")
    func testNeonVUTowerBottomToTopGeometry() throws {
        let height: CGFloat = 140.0
        let neon = WaveMeterLayerNSView(frame: NSRect(x: 0, y: 0, width: 8, height: height))
        neon.apply(
            mode: .neonVUTower,
            accentColor: .pink,
            progress: 0.3,
            duration: 180.0,
            playbackRate: 1.0,
            isPlaying: true,
            isAnimated: true,
            reduceMotion: true,
            isDark: true,
            width: 8.0,
            height: height
        )

        #expect(neon.isFlipped == true, "WaveMeterLayerNSView must override isFlipped so AppKit does not invert CALayer geometry")
        let frames = neon.neonBlockFrames
        #expect(frames.count >= 8)
        let first = try #require(frames.first)
        let last = try #require(frames.last)
        // With isFlipped == true (y = 0 at top, y = height at bottom), block 0 must sit
        // near the bottom (largest maxY) and every subsequent block must move strictly upward.
        #expect(first.maxY > height - 8.0)
        #expect(first.origin.y > last.origin.y)
        for idx in 1..<frames.count {
            #expect(frames[idx].origin.y < frames[idx - 1].origin.y)
        }
        neon.stop()
    }

    @Test("AudioRhythmDSP separates kick bass from vocals and detects rhythmic onsets without clipping")
    func testAudioRhythmDSPBandSeparationAndOnset() {
        let sampleRate = 48_000.0
        let blockSize = 512

        func synthSine(freqHz: Double, amplitude: Float, phaseOffset: Int, count: Int) -> [Float] {
            (0..<count).map { i in
                let t = Double(phaseOffset + i) / sampleRate
                return amplitude * Float(sin(2.0 * Double.pi * freqHz * t))
            }
        }

        // 1. Sub-bass 65Hz kick tone should dominate bass over vocal band
        var bassDSP = AudioRhythmDSP(sampleRate: sampleRate)
        var lastBass = AudioRhythmDSP.FrameAnalysis(level: 0, bass: 0, vocal: 0, beat: 0, rms: 0, isAudible: false)
        for frame in 0..<12 {
            let samples = synthSine(freqHz: 65.0, amplitude: 0.6, phaseOffset: frame * blockSize, count: blockSize)
            lastBass = bassDSP.processMonoFrames(count: blockSize) { samples[$0] }
        }
        #expect(lastBass.isAudible)
        #expect(lastBass.bass > lastBass.vocal * 2.0)

        // 2. 950Hz vocal formant tone should dominate vocal band over bass band
        var vocalDSP = AudioRhythmDSP(sampleRate: sampleRate)
        var lastVocal = AudioRhythmDSP.FrameAnalysis(level: 0, bass: 0, vocal: 0, beat: 0, rms: 0, isAudible: false)
        for frame in 0..<12 {
            let samples = synthSine(freqHz: 950.0, amplitude: 0.5, phaseOffset: frame * blockSize, count: blockSize)
            lastVocal = vocalDSP.processMonoFrames(count: blockSize) { samples[$0] }
        }
        #expect(lastVocal.isAudible)
        #expect(lastVocal.vocal > lastVocal.bass * 2.0)

        // 3. Kick burst on top of steady background triggers a strong onset pulse
        var onsetDSP = AudioRhythmDSP(sampleRate: sampleRate)
        for frame in 0..<20 {
            let bg = synthSine(freqHz: 440.0, amplitude: 0.12, phaseOffset: frame * blockSize, count: blockSize)
            _ = onsetDSP.processMonoFrames(count: blockSize) { bg[$0] }
        }
        var peakBeat: Float = 0
        for frame in 20..<24 {
            let bg = synthSine(freqHz: 440.0, amplitude: 0.12, phaseOffset: frame * blockSize, count: blockSize)
            let kick = synthSine(freqHz: 70.0, amplitude: 0.75, phaseOffset: frame * blockSize, count: blockSize)
            let analysis = onsetDSP.processMonoFrames(count: blockSize) { bg[$0] + kick[$0] }
            peakBeat = max(peakBeat, analysis.beat)
        }
        #expect(peakBeat > 0.35, "A sudden kick burst must register a clear onset trigger")
    }

    // MARK: - Layout cache invalidation on plugin settings

    @Test("paginatedPods/resolvedPhysicalLayout invalidate when plugin rail settings change")
    func testPluginRailSettingInvalidatesLayoutAndPaginationCaches() throws {
        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make(TestDefaults.uniqueName("phase2_layout_cache")))
        store.isDynamicBreathingEnabled = false
        store.pods.removeAll(where: { $0.id == "ai" })
        let leftIds: Set<String> = ["calendar", "todo"]
        var leftIndex = 0
        for idx in store.pods.indices where store.pods[idx].id != "calendar" && store.pods[idx].id != "todo" {
            store.pods[idx].edge = .right
            store.pods[idx].majorGroupId = nil
        }
        for idx in store.pods.indices where leftIds.contains(store.pods[idx].id) {
            store.pods[idx].edge = .left
            store.pods[idx].majorGroupId = nil
            store.pods[idx].range.start = Double(leftIndex) * 0.10 + 0.02
            // Large enough that the layout does not take the "deliberately
            // shortened" branch (which caps at standaloneMinimumRailHeight).
            store.pods[idx].range.length = store.pods[idx].id == "calendar" ? 0.8 : 0.5
            leftIndex += 1
            if !store.pods[idx].isEnabled {
                store.togglePodEnabled(id: store.pods[idx].id)
            }
        }
        store.calendarMaxRailEvents = 2

        // Page budget is 404pt at 500pt tall: calendar (2 chips) + todo fit on
        // one page, but an 8-chip calendar cannot.
        let totalHeight = 500.0
        let baselinePages = store.paginatedPods(for: .left, totalHeight: totalHeight)
        let baselineRevision = store.layoutRevision
        #expect(baselinePages.count == 1)

        store.calendarMaxRailEvents = 8
        #expect(store.layoutRevision > baselineRevision,
                "Changing calendarMaxRailEvents must invalidate the layout revision")

        let afterPages = store.paginatedPods(for: .left, totalHeight: totalHeight)
        #expect(afterPages.count > baselinePages.count,
                "paginatedPods must be recomputed, not served from a pre-setting cache")

        store.setRailPage(0, for: .left)
        let layout = store.resolvedPhysicalLayout(for: .left, totalHeight: totalHeight)
        let calendarItem = try #require(layout.first(where: { $0.pod.id == "calendar" }))
        #expect(calendarItem.spanH >= 300.0,
                "Calendar's expanded chip cap must grow its resolved rail span")

        let vitalsRevision = store.layoutRevision
        store._isVitalsDecomposed = true
        #expect(store.layoutRevision > vitalsRevision,
                "Changing vitals decomposition must invalidate the layout cache")
        #expect(store.minimumDrawerHeight(for: "vitals") >= 170.0,
                "Vitals decomposed minimum must be re-read from the new setting")
    }
}
