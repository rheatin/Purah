// Tests/PurahCoreTests/AlmaMemoryUITests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Alma Memory Evolution Wave C UI & State Tests", .serialized)
@MainActor
struct AlmaMemoryUITests {

    private static let snapshotDirectory = URL(
        fileURLWithPath: "/Users/char/.optimus/tmp/ses_-e5efd5f1933ffe9o2yjnuQ7Dw",
        isDirectory: true
    )

    private struct IsolatedFixture {
        let suiteName: String
        let defaults: UserDefaults
        let tempDir: URL
        let store: PurahWorkspaceStore
        let state: AIAssistantPluginState

        @MainActor
        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    @MainActor
    private func makeFixture(
        label: String,
        thresholds: CrystalThresholds = CrystalThresholds()
    ) throws -> IsolatedFixture {
        let suiteName = TestDefaults.uniqueName("alma_wave_c_\(label)")
        let defaults = TestDefaults.make(suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-tests-alma-wave-c-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_alma_\(label)", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_alma_\(label)", customStorage: fileStorage)
        let secretStore = InMemorySecretStore()
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let crystalService = MemoryCrystalService(memoryStore: memoryStore, thresholds: thresholds)
        let workspaceStore = PurahWorkspaceStore(userDefaults: defaults)

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: secretStore,
            memoryStore: memoryStore,
            crystalService: crystalService
        )
        state.boundStore = workspaceStore
        return IsolatedFixture(
            suiteName: suiteName,
            defaults: defaults,
            tempDir: tempDir,
            store: workspaceStore,
            state: state
        )
    }

    // MARK: - Unit Tests

    @Test("plantFocusSeed enforces 3-slot cap, backpack frees slot, promoteCrystalToFormal creates pinned permanent memory")
    func testFocusSeedsThreeSlotCapAndPromotionGate() throws {
        let fixture = try makeFixture(label: "seeds")
        defer { fixture.cleanup() }

        var toasts: [String] = []
        fixture.store.onToast = { message, _ in
            toasts.append(message)
        }

        #expect(fixture.state.plantFocusSeed(name: "PurahCore", summary: "Edge rail kernel architecture"))
        #expect(fixture.state.plantFocusSeed(name: "MemorySleep", summary: "3-layer lossless consolidation"))
        #expect(fixture.state.plantFocusSeed(name: "AmbientRail", summary: "Zero-block click-through"))
        #expect(fixture.state.activeFocusSeeds.count == 3)
        #expect(Set(fixture.state.activeFocusSeeds.compactMap(\.slot)) == Set([1, 2, 3]))

        // 4th seed must be blocked by the 3-slot cap and emit a friendly toast
        let fourthPlanted = fixture.state.plantFocusSeed(name: "VoiceEngine", summary: "Whisper dictation")
        #expect(!fourthPlanted)
        #expect(fixture.state.activeFocusSeeds.count == 3)
        #expect(!toasts.isEmpty)

        // Moving slot #2 to backpack frees that slot
        let secondSeed = try #require(fixture.state.activeFocusSeeds.first(where: { $0.name == "MemorySleep" }))
        fixture.state.toggleFocusSeedSlot(id: secondSeed.id)
        #expect(fixture.state.activeFocusSeeds.count == 2)
        #expect(fixture.state.memoryCrystals.first(where: { $0.id == secondSeed.id })?.dormant == true)

        // Promoting #1 creates a pinned permanent PersonalMemoryItem and frees its slot
        let firstSeed = try #require(fixture.state.activeFocusSeeds.first(where: { $0.name == "PurahCore" }))
        let promoted = try #require(fixture.state.promoteCrystalToFormal(id: firstSeed.id))
        #expect(promoted.isPinned == true)
        #expect(promoted.durability == .permanent)
        #expect(promoted.content.contains("PurahCore"))
        #expect(fixture.state.personalMemories.contains(where: { $0.id == promoted.id }))
        #expect(fixture.state.activeFocusSeeds.count == 1)

        // Now we can reactivate the backpack seed into a free slot
        fixture.state.toggleFocusSeedSlot(id: secondSeed.id)
        #expect(fixture.state.activeFocusSeeds.count == 2)
        #expect(fixture.state.activeFocusSeeds.contains(where: { $0.id == secondSeed.id }))
    }

    @Test("previewMemorySleep and applyMemorySleep archive duplicates and restoreArchivedMemory restores them")
    func testSleepPreviewApplyAndRestore() async throws {
        let fixture = try makeFixture(label: "sleep")
        defer { fixture.cleanup() }

        var toasts: [String] = []
        fixture.store.onToast = { message, _ in
            toasts.append(message)
        }

        let now = Date()
        let past = now.addingTimeInterval(-3 * 86_400)
        let expiredPast = now.addingTimeInterval(-45 * 86_400)

        // Exact duplicate pair + 1 expired temporary memory
        let survivor = fixture.state.addManualMemory(
            category: .preference,
            content: "Always reply in concise Chinese with Swift 6 snippets",
            isPinned: true,
            durability: .permanent,
            now: past
        )
        let duplicate = fixture.state.addManualMemory(
            category: .preference,
            content: "always reply in concise chinese with swift 6 snippets.",
            isPinned: false,
            durability: .permanent,
            now: past
        )
        let expiredTemp = fixture.state.addManualMemory(
            category: .project,
            content: "Temporary beta sprint branch hotfix note",
            isPinned: false,
            durability: .temporary,
            expiresInDays: 5,
            now: expiredPast
        )
        #expect(survivor != nil && duplicate != nil && expiredTemp != nil)
        #expect(fixture.state.personalMemories.count == 3)
        #expect(fixture.state.archivedPersonalMemories.isEmpty)

        // Preview must NOT mutate store
        await fixture.state.previewMemorySleep(now: now)
        let preview = try #require(fixture.state.pendingSleepPreviewReport)
        #expect(preview.isDryRun == true)
        #expect(preview.exactDuplicatesArchived == 1)
        #expect(preview.expiredTemporaryArchived == 1)
        #expect(preview.totalActionsProposed == 2)
        #expect(fixture.state.personalMemories.count == 3)
        #expect(fixture.state.archivedPersonalMemories.isEmpty)

        // Apply archives duplicates & expired items, refreshes snapshot, clears preview, posts toast
        let applied = await fixture.state.applyMemorySleep(now: now)
        #expect(applied.isDryRun == false)
        #expect(fixture.state.pendingSleepPreviewReport == nil)
        #expect(fixture.state.personalMemories.count == 1)
        #expect(fixture.state.personalMemories.first?.id == survivor?.id)
        #expect(fixture.state.archivedPersonalMemories.count == 2)
        #expect(fixture.state.lastSleepRunSummary != nil)
        #expect(!toasts.isEmpty)

        // Restore one archived memory back into personalMemories
        let archivedTarget = try #require(fixture.state.archivedPersonalMemories.first(where: { $0.archivedReason == "exact_dup" }))
        fixture.state.restoreArchivedMemory(archiveId: archivedTarget.id)
        #expect(fixture.state.personalMemories.count == 2)
        #expect(fixture.state.archivedPersonalMemories.count == 1)
    }

    @Test("toggleCurrentSessionIncognito blocks crystal and memory writes during turn crystallization")
    func testIncognitoBlocksCrystalWrites() throws {
        let lowThresholds = CrystalThresholds(
            contourCount: 2,
            contourTurns: 2,
            contourSpread: 1,
            nucleusCount: 3,
            nucleusTurns: 3,
            nucleusSpread: 1,
            dormantAfterDays: 14,
            maxSeedSlots: 3
        )
        let fixture = try makeFixture(label: "incognito", thresholds: lowThresholds)
        defer { fixture.cleanup() }

        #expect(fixture.state.plantFocusSeed(name: "SecretProject"))
        #expect(fixture.state.isCurrentSessionIncognito == false)

        // Turn ON incognito
        fixture.state.toggleCurrentSessionIncognito()
        #expect(fixture.state.isCurrentSessionIncognito == true)

        let sessionId = fixture.state.activeSessionId
        for i in 1...4 {
            fixture.state.recordCrystallizationForTurn(
                userMessage: "Working on 《HiddenEngine》 and SecretProject iteration \(i)",
                sessionId: sessionId,
                turnId: "incognito-turn-\(i)"
            )
        }

        // Zero mentions recorded on seed and zero contours/nuclei created while incognito!
        #expect(fixture.state.activeFocusSeeds.first?.mentionCount == 0)
        #expect(fixture.state.crystalContourCount == 0)
        #expect(fixture.state.memoryCrystals.filter { $0.origin == .nucleus }.isEmpty)

        // Turn OFF incognito -> deterministic crystallization resumes cleanly
        fixture.state.toggleCurrentSessionIncognito()
        #expect(fixture.state.isCurrentSessionIncognito == false)
        for i in 1...3 {
            fixture.state.recordCrystallizationForTurn(
                userMessage: "Continuing 《VisibleEngine》 and SecretProject step \(i)",
                sessionId: sessionId,
                turnId: "normal-turn-\(i)"
            )
        }
        #expect(fixture.state.activeFocusSeeds.first?.mentionCount == 3)
        #expect(fixture.state.memoryCrystals.contains(where: { $0.origin == .nucleus && $0.name == "VisibleEngine" }))
    }

    @Test("addManualMemory and updatePersonalMemory persist durability and expiresAt")
    func testMemoryDurabilityAddAndUpdate() throws {
        let fixture = try makeFixture(label: "durability")
        defer { fixture.cleanup() }

        let now = Date()
        let added = try #require(fixture.state.addManualMemory(
            category: .project,
            content: "Temporary Q4 release checklist",
            durability: .temporary,
            expiresInDays: 14,
            now: now
        ))
        #expect(added.durability == .temporary)
        let expiry = try #require(added.expiresAt)
        #expect(abs(expiry.timeIntervalSince(now) - 14 * 86_400) < 5)

        fixture.state.updatePersonalMemory(
            id: added.id,
            content: "Permanent release standard",
            durability: .permanent,
            now: now
        )
        let updated = try #require(fixture.state.personalMemories.first(where: { $0.id == added.id }))
        #expect(updated.durability == .permanent)
        #expect(updated.expiresAt == nil)
    }

    // MARK: - UI Snapshot Verification Tests

    @Test("Snapshot: 340pt Dark Memory Book with Sleep Preview banner & durability badges")
    func testSnapshotMemoryBookSleepPreview340Dark() async throws {
        let fixture = try makeFixture(label: "snap_sleep_340_dark")
        defer { fixture.cleanup() }

        let savedLang = LocalizationManager.shared.currentLanguage
        LocalizationManager.shared.currentLanguage = .chinese
        defer { LocalizationManager.shared.currentLanguage = savedLang }

        let now = Date()
        let past = now.addingTimeInterval(-3 * 3600)
        let m1 = try #require(fixture.state.addManualMemory(
            category: .preference,
            content: "回答偏好简洁中文，代码优先使用 Swift 6 严格并发写法",
            isPinned: true,
            durability: .permanent,
            now: past
        ))
        _ = fixture.state.memoryStore.recallStructured(query: "Swift 6 简洁中文", markRecalled: true, now: now)
        _ = fixture.state.memoryStore.recallStructured(query: "Swift 6 简洁中文", markRecalled: true, now: now)
        _ = fixture.state.memoryStore.recallStructured(query: "Swift 6 简洁中文", markRecalled: true, now: now)

        _ = fixture.state.addManualMemory(
            category: .preference,
            content: "回答偏好简洁中文，代码优先使用 Swift 6 严格并发写法。",
            isPinned: false,
            durability: .permanent,
            now: past
        )
        _ = fixture.state.addManualMemory(
            category: .project,
            content: "本周五前完成 Wave C 记忆手札与无痕对话视觉验收",
            isPinned: false,
            durability: .temporary,
            expiresInDays: 12,
            now: now
        )
        _ = fixture.state.addManualMemory(
            category: .decision,
            content: "临时测试分支清理备忘（已过期示例）",
            isPinned: false,
            durability: .temporary,
            expiresInDays: 1,
            now: now.addingTimeInterval(-10 * 86_400)
        )
        fixture.state.refreshMemorySnapshot()
        #expect(fixture.state.personalMemories.first(where: { $0.id == m1.id })?.recallCount ?? 0 >= 1)

        await fixture.state.previewMemorySleep(now: now)
        #expect(fixture.state.pendingSleepPreviewReport?.totalActionsProposed == 2)

        let view = AIMemoryBookOverlayView(state: fixture.state, store: fixture.store, initialFilter: .all)
        try captureAndAssertSnapshot(
            view: view,
            size: NSSize(width: 340, height: 520),
            isDark: true,
            filename: "alma_membook_sleep_340_dark.png"
        )
    }

    @Test("Snapshot: 420pt Light Memory Book Crystals tab with 3 Focus Seeds, Candidate Nucleus & Contour footer")
    func testSnapshotMemoryBookCrystals420Light() throws {
        let thresholds = CrystalThresholds(
            contourCount: 2,
            contourTurns: 2,
            contourSpread: 1,
            nucleusCount: 3,
            nucleusTurns: 3,
            nucleusSpread: 2,
            dormantAfterDays: 14,
            maxSeedSlots: 3
        )
        let fixture = try makeFixture(label: "snap_crystals_420_light", thresholds: thresholds)
        defer { fixture.cleanup() }

        let savedLang = LocalizationManager.shared.currentLanguage
        LocalizationManager.shared.currentLanguage = .chinese
        defer { LocalizationManager.shared.currentLanguage = savedLang }

        let day1 = Date().addingTimeInterval(-2 * 86_400)
        let day2 = Date()
        let occ1 = CrystalOccurrence(sessionId: "s1", turnId: "t1", day: CrystalOccurrence.dayString(from: day1))
        let occ2 = CrystalOccurrence(sessionId: "s2", turnId: "t2", day: CrystalOccurrence.dayString(from: day2))
        let occ3 = CrystalOccurrence(sessionId: "s2", turnId: "t3", day: CrystalOccurrence.dayString(from: day2))

        // Plant 3 Focus Seeds (fills 3/3 slots)
        #expect(fixture.state.plantFocusSeed(name: "PurahCore", summary: "macOS 边缘轨窗口与点击穿透核心架构"))
        #expect(fixture.state.plantFocusSeed(name: "AlmaMemory", summary: "睡眠整理、30天回收站与双通道记忆结晶"))
        #expect(fixture.state.plantFocusSeed(name: "LiquidGlass", summary: "主题令牌系统与物理共面滑出动效"))

        // Scan turns so Focus Seeds get mentions & shared-turn relations
        _ = fixture.state.crystalService.scanActiveSeeds(userText: "重构 PurahCore 与 AlmaMemory 的 SQLite 同步路径", occurrence: occ1, now: day1)
        _ = fixture.state.crystalService.scanActiveSeeds(userText: "验证 PurahCore 和 AlmaMemory 在 340pt 下的渲染表现", occurrence: occ2, now: day2)
        _ = fixture.state.crystalService.scanActiveSeeds(userText: "微调 LiquidGlass 边框对比度与 AlmaMemory 徽章", occurrence: occ3, now: day2)

        // Nucleate an emerging candidate nucleus across 2 days & 3 turns
        _ = fixture.state.crystalService.recordTurnTerms(["深海引擎"], occurrence: occ1, now: day1)
        _ = fixture.state.crystalService.recordTurnTerms(["深海引擎"], occurrence: occ2, now: day2)
        _ = fixture.state.crystalService.recordTurnTerms(["深海引擎"], occurrence: occ3, now: day2)

        // Create 2 latent contours for the anonymous contour footer
        _ = fixture.state.crystalService.recordTurnTerms(["极光协议", "星尘路由"], occurrence: occ1, now: day1)
        _ = fixture.state.crystalService.recordTurnTerms(["极光协议", "星尘路由"], occurrence: occ2, now: day2)

        fixture.state.refreshMemorySnapshot()
        #expect(fixture.state.activeFocusSeeds.count == 3)
        #expect(fixture.state.crystalContourCount == 2)

        let view = AIMemoryBookOverlayView(state: fixture.state, store: fixture.store, initialFilter: .crystals)
        try captureAndAssertSnapshot(
            view: view,
            size: NSSize(width: 420, height: 560),
            isDark: false,
            filename: "alma_membook_crystals_420_light.png"
        )
    }

    @Test("Snapshot: 340pt Dark Memory Book 30-day Recycle Bin tab with Restore buttons")
    func testSnapshotMemoryBookArchive340Dark() throws {
        let fixture = try makeFixture(label: "snap_archive_340_dark")
        defer { fixture.cleanup() }

        let savedLang = LocalizationManager.shared.currentLanguage
        LocalizationManager.shared.currentLanguage = .chinese
        defer { LocalizationManager.shared.currentLanguage = savedLang }

        let now = Date()
        let item1 = try #require(fixture.state.addManualMemory(
            category: .preference,
            content: "旧版重复偏好：始终用中文回复并附带类型注释",
            now: now.addingTimeInterval(-3600)
        ))
        let item2 = try #require(fixture.state.addManualMemory(
            category: .project,
            content: "临时出差行程安排：周三下午两点飞往深圳参加评审会",
            durability: .temporary,
            expiresInDays: 7,
            now: now.addingTimeInterval(-7200)
        ))
        let item3 = try #require(fixture.state.addManualMemory(
            category: .decision,
            content: "早期方案：在顶部 Header 增加第四个无痕按钮（已废弃）",
            now: now.addingTimeInterval(-10800)
        ))

        _ = fixture.state.memoryStore.archiveMemory(id: item1.id, reason: "exact_dup", now: now.addingTimeInterval(-600))
        _ = fixture.state.memoryStore.archiveMemory(id: item2.id, reason: "expired", now: now.addingTimeInterval(-1800))
        _ = fixture.state.memoryStore.archiveMemory(id: item3.id, reason: "user_delete", now: now.addingTimeInterval(-3600))
        fixture.state.refreshMemorySnapshot()
        #expect(fixture.state.archivedPersonalMemories.count == 3)

        let view = AIMemoryBookOverlayView(state: fixture.state, store: fixture.store, initialFilter: .archive)
        try captureAndAssertSnapshot(
            view: view,
            size: NSSize(width: 340, height: 480),
            isDark: true,
            filename: "alma_membook_archive_340_dark.png"
        )
    }

    @Test("Snapshot: 340pt Dark AIAssistantThreadView with active Incognito strip & composer pill")
    func testSnapshotIncognitoThread340Dark() throws {
        let fixture = try makeFixture(label: "snap_incognito_340_dark")
        defer { fixture.cleanup() }

        let savedLang = LocalizationManager.shared.currentLanguage
        LocalizationManager.shared.currentLanguage = .chinese
        defer { LocalizationManager.shared.currentLanguage = savedLang }

        fixture.state.toggleCurrentSessionIncognito()
        #expect(fixture.state.isCurrentSessionIncognito == true)

        if let sIdx = fixture.state.sessions.firstIndex(where: { $0.id == fixture.state.activeSessionId }) {
            fixture.state.sessions[sIdx].messages = [
                AIChatMessage(
                    role: .user,
                    content: "帮我快速草拟一封私密邮件，不要写入长期记忆。"
                ),
                AIChatMessage(
                    role: .assistant,
                    content: "好的，当前会话处于**无痕模式**，不会读取也不会写入任何个人记忆或结晶。请告诉我收件人与核心要点。"
                )
            ]
        }

        let askRole = AIRolePreset.from(action: .ask)
        let cardWidth: CGFloat = 340
        let cardHeight: CGFloat = 440
        let tokens = PurahSurfaceTokens(colorScheme: .dark)
        let shape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)

        let framedView = AIAssistantThreadView(
            role: askRole,
            state: fixture.state,
            store: fixture.store,
            cardWidth: cardWidth - 16,
            cardHeight: cardHeight - 16,
            initialComposerExpanded: true
        )
        .padding(8)
        .frame(width: cardWidth, height: cardHeight)
        .background {
            PurahMenuSurfaceBackground(
                shape: shape,
                tokens: tokens,
                placement: .withinWindow
            )
        }
        .clipShape(shape)

        try captureAndAssertSnapshot(
            view: framedView,
            size: NSSize(width: cardWidth, height: cardHeight),
            isDark: true,
            filename: "alma_incognito_thread_340_dark.png"
        )
    }

    // MARK: - Real NSWindow + NSHostingView Snapshot Harness

    private func captureAndAssertSnapshot<V: View>(
        view: V,
        size: NSSize,
        isDark: Bool,
        filename: String
    ) throws {
        try FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
        let outputURL = Self.snapshotDirectory.appendingPathComponent(filename)

        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let rootView = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.purahContextMenuEnabled, false)
            .frame(width: size.width, height: size.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let previousAppearance = NSApp?.appearance
        NSApp?.appearance = appearance
        defer { NSApp?.appearance = previousAppearance }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        hosting.layoutSubtreeIfNeeded()

        let fitting = hosting.fittingSize
        #expect(fitting.width.isFinite && fitting.height.isFinite)
        #expect(fitting.width > 0 && fitting.height > 0)
        #expect(
            fitting.width <= size.width + 1.0,
            "Horizontal overflow in \(filename) at \(size.width)pt: fitting.width=\(fitting.width)"
        )
        #expect(hosting.bounds.width == size.width)
        #expect(hosting.bounds.height == size.height)

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }

        // Assert non-empty & non-black compositing across sampled pixels
        let pixelW = rep.pixelsWide
        let pixelH = rep.pixelsHigh
        #expect(pixelW > 0 && pixelH > 0)
        var nonBlackPixels = 0
        var visiblePixels = 0
        let stepX = max(1, pixelW / 32)
        let stepY = max(1, pixelH / 32)
        for y in stride(from: 0, to: pixelH, by: stepY) {
            for x in stride(from: 0, to: pixelW, by: stepX) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.alphaComponent > 0.05 {
                    visiblePixels += 1
                    let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                    if luminance > 0.02 {
                        nonBlackPixels += 1
                    }
                }
            }
        }
        #expect(visiblePixels > 20, "\(filename) rendered mostly transparent (\(visiblePixels) visible samples)")
        #expect(nonBlackPixels > 20, "\(filename) rendered black/uncomposited (\(nonBlackPixels) non-black samples)")

        let png = try #require(rep.representation(using: .png, properties: [:]))
        #expect(png.count > 2_000, "\(filename) PNG unexpectedly tiny (\(png.count) bytes)")
        try png.write(to: outputURL, options: .atomic)
        window.orderOut(nil)
    }
}
