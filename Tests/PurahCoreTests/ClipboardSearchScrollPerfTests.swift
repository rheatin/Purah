// Tests/PurahCoreTests/ClipboardSearchScrollPerfTests.swift
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PurahApp
@testable import PurahCore
@testable import PurahUI

@Suite("Clipboard Search & Scroll Performance Regression Tests", .serialized)
@MainActor
struct ClipboardSearchScrollPerfTests {

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0
    }

    private static func collectSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = []
        func walk(_ view: NSView) {
            result.append(view)
            for child in view.subviews {
                walk(child)
            }
        }
        walk(root)
        return result
    }

    /// Generates a deterministic 300-item clipboard dataset matching real user workloads:
    /// - 250 text items of ~4 KB–8 KB each (realistic JSON, structured logs, and URLs)
    ///   with exactly 40 items matching query `"callback"`
    /// - 30 color items
    /// - 20 image items (isolated synthetic paths, never touching user storage)
    private static func makeRealisticClipboardItems() -> [ClipboardItem] {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        var items: [ClipboardItem] = []
        items.reserveCapacity(300)

        // Realistic non-matching log/JSON/URL lines intentionally free of the letter 'k'/'K'
        // so query "callback" cannot accidentally subsequence-match non-matching payloads,
        // exercising the real worst-case non-matching search path across 210 large text items.
        let nonMatchingJsonChunk = #"{"service":"gateway-edge","region":"us-west-2","status":200,"latency_ms":14.2,"trace_id":"0194f2a8c7d3e901","endpoint":"https://api.purah.dev/v2/events/stream?format=json&page=3","message":"Dispatched steady telemetry frame without retry"}"# + "\n"
        let nonMatchingLogChunk = "2026-12-11T10:42:18.412Z INFO  [session.router] route=/v2/surface/layout duration=3.8ms client=macos-15.4 digest=9a8b7c6d5e4f3a2b1c0d status=READY\n"
        let nonMatchingURLChunk = "https://cdn.purah.dev/assets/releases/2026.12/bundle-arm64.tar.gz?sig=a1b2c3d4e5f60718293a4b5c6d7e8f90&region=us-west-2&retry=0&mode=direct\n"

        let matchingSnippets = [
            #"{"event":"oauth_callback","callback_url":"https://api.purah.dev/auth/callback?state=9f8e7d","status":200}"#,
            "2026-12-11T10:45:00.120Z INFO  [webhook.dispatch] invoked onAuthCallback handler latency=2.1ms",
            "https://api.purah.dev/v2/integrations/stripe/callback?delivery=44192&attempt=1&verified=true",
            #"{"handler":"registerCallback","queue":"com.purah.sync.main","elapsed_ms":0.84,"result":"accepted"}"#
        ]

        var matchedTextCount = 0
        for i in 0..<250 {
            let isMatch = (i % 6 == 0 && matchedTextCount < 40)
            let targetBytes = 4_200 + ((i * 521) % 3_900) // ~4.2 KB – 8.1 KB
            let chunk: String
            switch i % 3 {
            case 0: chunk = nonMatchingJsonChunk
            case 1: chunk = nonMatchingLogChunk
            default: chunk = nonMatchingURLChunk
            }

            let repeatCount = max(1, targetBytes / chunk.utf8.count)
            var payload = String(repeating: chunk, count: repeatCount)
            if isMatch {
                matchedTextCount += 1
                let snippet = matchingSnippets[i % matchingSnippets.count]
                // Place match at varying offsets (near top, middle, or tail)
                switch matchedTextCount % 3 {
                case 0:
                    payload = "\(snippet)\n" + payload
                case 1:
                    let mid = payload.index(payload.startIndex, offsetBy: payload.count / 2)
                    payload.insert(contentsOf: "\n\(snippet)\n", at: mid)
                default:
                    payload.append("\n\(snippet)\n")
                }
            }

            items.append(
                ClipboardItem(
                    id: "perf-text-\(i)",
                    type: .text(payload),
                    timestamp: baseDate.addingTimeInterval(Double(-i * 30)),
                    isFavorite: isMatch && (matchedTextCount <= 5)
                )
            )
        }

        // 30 color items
        for i in 0..<30 {
            let r = Double((i * 37) % 256) / 255.0
            let g = Double((i * 73 + 40) % 256) / 255.0
            let b = Double((i * 113 + 80) % 256) / 255.0
            let hex = String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
            items.append(
                ClipboardItem(
                    id: "perf-color-\(i)",
                    type: .color(hex: hex, red: r, green: g, blue: b, alpha: 1.0),
                    timestamp: baseDate.addingTimeInterval(Double(-(250 + i) * 30)),
                    isFavorite: i < 2
                )
            )
        }

        // 20 image items (synthetic isolated paths)
        for i in 0..<20 {
            let filePath = "/tmp/purah_isolated_perf_capture_\(i).png"
            let thumbPath = "/tmp/purah_isolated_perf_thumb_\(i).png"
            items.append(
                ClipboardItem(
                    id: "perf-image-\(i)",
                    type: .image(
                        filePath: filePath,
                        thumbnailPath: thumbPath,
                        pixelWidth: 1440,
                        pixelHeight: 900,
                        byteSize: 245_760 + i * 4_096
                    ),
                    timestamp: baseDate.addingTimeInterval(Double(-(280 + i) * 30)),
                    isFavorite: false
                )
            )
        }

        return items
    }

    // MARK: - Test 1: Repeated state.filteredItems access during active search

    @Test("Test 1: Repeated filteredItems reads during search stay under 5ms (30 reads) and 50ms (cold pass)")
    func testRepeatedFilteredItemsAccessDuringSearchScroll() {
        let (service, cleanupService) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanupService() }

        let suiteName = TestDefaults.uniqueName("clipboard_search_perf_filtered")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "clipboard-perf-1", defaults: defaults)
        let state = ClipboardPluginState(storage: storage, service: service)
        state.items = Self.makeRealisticClipboardItems()
        #expect(state.items.count == 300)

        state.searchText = "callback"

        let clock = ContinuousClock()

        // Single-pass cold search
        let coldStart = clock.now
        let firstResult = state.filteredItems
        let coldMs = Self.milliseconds(coldStart.duration(to: clock.now))

        #expect(firstResult.count == 40, "Expected exactly 40 items matching 'callback', got \(firstResult.count)")

        // 30 consecutive accesses while items, searchText, and selectedFilter are unchanged
        let repeatStart = clock.now
        var accumulatedCount = 0
        for _ in 0..<30 {
            accumulatedCount += state.filteredItems.count
        }
        let repeat30Ms = Self.milliseconds(repeatStart.duration(to: clock.now))

        let coldFormatted = String(format: "%.2f", coldMs)
        let repeatFormatted = String(format: "%.2f", repeat30Ms)
        let avgFormatted = String(format: "%.2f", repeat30Ms / 30.0)

        #expect(accumulatedCount == firstResult.count * 30)
        #expect(
            coldMs < 50.0,
            "Single cold search across 300 items took \(coldFormatted)ms (budget: < 50.0ms)"
        )
        #expect(
            repeat30Ms < 5.0,
            "30 unchanged filteredItems accesses took \(repeatFormatted)ms (\(avgFormatted)ms/read; budget: < 5.0ms total)"
        )
    }

    // MARK: - Test 2: Scrolling / hovering across 20 visible cards in ClipboardFullDrawerView

    @Test("Test 2: Hovering across 20 visible cards in ClipboardFullDrawerView during search stays under 180ms")
    func testClipboardFullDrawerHoverScrollDuringActiveSearch() async throws {
        try await HoverPreviewControllerTestGate.withLock {
            try runClipboardFullDrawerHoverScrollDuringActiveSearch()
        }
    }

    private func runClipboardFullDrawerHoverScrollDuringActiveSearch() throws {
        ClipboardHoverPreviewController.shared.forceHide()
        defer { ClipboardHoverPreviewController.shared.forceHide() }

        let (service, cleanupService) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanupService() }

        let suiteName = TestDefaults.uniqueName("clipboard_search_perf_drawer_hover")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_clip_search_perf_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let storage = ScopedPluginStorage(pluginId: "clipboard-perf-2", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "clipboard-perf-2", customBaseDirectory: tmpDir)
        let state = ClipboardPluginState(storage: storage, service: service)
        state.items = Self.makeRealisticClipboardItems()
        state.searchText = "callback"

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let pod = try #require(store.pods.first(where: { $0.id == "clipboard" }))
        let context = PurahPluginContext(
            pod: pod,
            edge: .left,
            railWidth: 8,
            slotHeight: 520,
            drawerWidth: 380,
            isExpanded: true,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            storage: storage,
            fileStorage: fileStorage,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        let drawerSize = NSSize(width: 380, height: 520)
        let rootView = ClipboardFullDrawerView(state: state, context: context)
            .frame(width: drawerSize.width, height: drawerSize.height)
            .environment(\.colorScheme, .dark)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: drawerSize)

        let window = NSWindow(
            contentRect: NSRect(x: -4_000, y: -4_000, width: drawerSize.width, height: drawerSize.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        // Warm up initial layout, CoreText/SF Symbol caches, and initial search pass
        hostingView.layoutSubtreeIfNeeded()

        let scrollView = Self.collectSubviews(in: hostingView).compactMap { $0 as? NSScrollView }.first

        func visibleHoverViews() -> [PurahActiveHoverNSView] {
            Self.collectSubviews(in: hostingView)
                .compactMap { $0 as? PurahActiveHoverNSView }
                .filter { !$0.bounds.intersection($0.visibleRect).isEmpty }
                .sorted { lhs, rhs in
                    let lY = lhs.convert(lhs.bounds, to: nil).midY
                    let rY = rhs.convert(rhs.bounds, to: nil).midY
                    return lY > rY // top-to-bottom in AppKit window coordinates
                }
        }

        let initialVisible = visibleHoverViews()
        #expect(!initialVisible.isEmpty, "Expected materialized visible PurahActiveHoverNSView cards in ClipboardFullDrawerView")

        let clock = ContinuousClock()
        let start = clock.now

        var transitions = 0
        var visitedIds = Set<ObjectIdentifier>()
        var scrollOffsetY: CGFloat = 0
        var eventSeq = 1

        while transitions < 20 {
            let candidates = visibleHoverViews()
            let batch = candidates.filter { !visitedIds.contains(ObjectIdentifier($0)) }
            let targets: [PurahActiveHoverNSView]
            if !batch.isEmpty {
                targets = batch
            } else if let scrollView {
                // Scroll down to materialize more matching cards in the LazyVStack
                let clipView = scrollView.contentView
                let docHeight = scrollView.documentView?.bounds.height ?? 0
                let maxScroll = max(0, docHeight - clipView.bounds.height)
                if maxScroll > 0 && scrollOffsetY < maxScroll - 4.0 {
                    scrollOffsetY = min(maxScroll, scrollOffsetY + 260.0)
                } else {
                    scrollOffsetY = 0
                    visitedIds.removeAll()
                }
                let targetY: CGFloat = clipView.isFlipped
                    ? scrollOffsetY
                    : max(0, docHeight - clipView.bounds.height - scrollOffsetY)
                clipView.scroll(to: NSPoint(x: 0, y: targetY))
                scrollView.reflectScrolledClipView(clipView)
                hostingView.layoutSubtreeIfNeeded()
                let scrolledCandidates = visibleHoverViews()
                let fresh = scrolledCandidates.filter { !visitedIds.contains(ObjectIdentifier($0)) }
                targets = fresh.isEmpty ? scrolledCandidates : fresh
            } else {
                visitedIds.removeAll()
                targets = candidates
            }

            guard !targets.isEmpty else { break }

            for hoverView in targets where transitions < 20 {
                let visibleRect = hoverView.bounds.intersection(hoverView.visibleRect)
                guard !visibleRect.isEmpty else { continue }
                let localCenter = NSPoint(x: visibleRect.midX, y: visibleRect.midY)
                let winPoint = hoverView.convert(localCenter, to: nil)
                let now = ProcessInfo.processInfo.systemUptime

                let enterEvent = try #require(
                    NSEvent.enterExitEvent(
                        with: .mouseEntered,
                        location: winPoint,
                        modifierFlags: [],
                        timestamp: now,
                        windowNumber: window.windowNumber,
                        context: nil,
                        eventNumber: eventSeq,
                        trackingNumber: eventSeq,
                        userData: nil
                    )
                )
                eventSeq += 1
                hoverView.mouseEntered(with: enterEvent)
                #expect(hoverView.isPointerInside, "Expected PurahActiveHoverNSView to register mouseEntered")
                hostingView.layoutSubtreeIfNeeded()

                let exitEvent = try #require(
                    NSEvent.enterExitEvent(
                        with: .mouseExited,
                        location: NSPoint(x: -50, y: -50),
                        modifierFlags: [],
                        timestamp: now + 0.001,
                        windowNumber: window.windowNumber,
                        context: nil,
                        eventNumber: eventSeq,
                        trackingNumber: eventSeq,
                        userData: nil
                    )
                )
                eventSeq += 1
                hoverView.mouseExited(with: exitEvent)
                #expect(!hoverView.isPointerInside, "Expected PurahActiveHoverNSView to register mouseExited")
                hostingView.layoutSubtreeIfNeeded()

                visitedIds.insert(ObjectIdentifier(hoverView))
                transitions += 1
            }
        }

        let totalMs = Self.milliseconds(start.duration(to: clock.now))
        let totalFormatted = String(format: "%.2f", totalMs)
        let perCardFormatted = String(format: "%.2f", totalMs / Double(max(transitions, 1)))

        #expect(transitions == 20, "Expected 20 card hover transitions, ran \(transitions)")
        #expect(
            totalMs < 180.0,
            "20 card hover transitions during active search took \(totalFormatted)ms (\(perCardFormatted)ms/card; budget: < 180.0ms total / < 9.0ms per card)"
        )
    }

    // MARK: - Test 3: FuzzySearchEngine correctness & non-matching fast path

    @Test("Test 3: FuzzySearchEngine correctness and 300 non-matching 8KB targets stay under 40ms")
    func testFuzzySearchEngineCorrectnessAndNonMatchingFastPath() {
        // 1. Correctness invariants
        let empty = FuzzySearchEngine.match(query: "   ", in: "anything")
        #expect(empty.matched && empty.score == 0)

        let earlyExact = FuzzySearchEngine.match(query: "callback", in: "callback handler in main loop")
        let lateExact = FuzzySearchEngine.match(query: "callback", in: "this long prefix comes before the callback handler")
        #expect(earlyExact.matched && lateExact.matched)
        #expect(earlyExact.score > lateExact.score, "Earlier exact substring match should outscore later match")

        let caseInsensitive = FuzzySearchEngine.match(query: "CaLlBaCk", in: "dispatchCallbackNow")
        #expect(caseInsensitive.matched)

        let wordPrefix = FuzzySearchEngine.match(query: "pur", in: "Project Purah Workspace")
        #expect(wordPrefix.matched)

        let subsequence = FuzzySearchEngine.match(query: "cburl", in: "webhook_callback_url")
        #expect(subsequence.matched && subsequence.score > 0)

        let nonMatch = FuzzySearchEngine.match(query: "xyzzy_nomatch", in: "hello world clipboard entry")
        #expect(!nonMatch.matched && nonMatch.score == 0)

        // 2. Non-matching 300 x 8 KB benchmark (intentionally omits 'z'/'Z' so "xyzzy_nomatch" cannot subsequence-match)
        let chunk = #"{"timestamp":"2026-12-11T10:42:18UTC","service":"clipboard-sync","level":"INFO","request_id":"req_9481726354","message":"Processed text entry smoothly without overflow","path":"/v2/items/recent?limit=50"}"# + "\n"
        let single8KB = String(repeating: chunk, count: max(1, 8_192 / chunk.utf8.count))
        let targets: [String] = (0..<300).map { idx in
            "entry-\(idx)\n" + single8KB
        }

        let clock = ContinuousClock()
        let start = clock.now
        var matchCount = 0
        for target in targets {
            let res = FuzzySearchEngine.match(query: "xyzzy_nomatch", in: target)
            if res.matched {
                matchCount += 1
            }
        }
        let elapsedMs = Self.milliseconds(start.duration(to: clock.now))

        let elapsedFormatted = String(format: "%.2f", elapsedMs)

        #expect(matchCount == 0, "Expected 0 matches for 'xyzzy_nomatch', got \(matchCount)")
        #expect(
            elapsedMs < 40.0,
            "300 non-matching 8KB FuzzySearchEngine.match calls took \(elapsedFormatted)ms (budget: < 40.0ms)"
        )
    }
}
