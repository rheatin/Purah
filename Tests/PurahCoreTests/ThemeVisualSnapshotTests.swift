import Testing
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Theme Visual Snapshot Capture")
@MainActor
struct ThemeVisualSnapshotTests {
    private static var shouldCapture: Bool {
        ProcessInfo.processInfo.environment["PURAH_CAPTURE_SNAPSHOTS"] == "1"
    }

    private func outputDirectory() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/theme-visual-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func renderPNG<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool,
        to url: URL
    ) throws {
        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let rootView = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .frame(width: size.width, height: size.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        // The harness renders through the real `NSApp`, so whatever appearance
        // the Mac happens to be in leaks into dynamic colors. Without this lock
        // a light capture on a dark-mode machine came out inverted — the notes
        // body measured 1.47:1 in `07_drawers_light_liquid-native.png`.
        let previousAppearance = NSApp?.appearance
        NSApp?.appearance = appearance
        defer { NSApp?.appearance = previousAppearance }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.title = "Purah - Settings"
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            Issue.record("Failed to allocate bitmapImageRep for \(url.lastPathComponent)")
            return
        }
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("Failed to encode PNG for \(url.lastPathComponent)")
            return
        }
        try png.write(to: url, options: .atomic)
        window.orderOut(nil)
    }

    private func makePopulatedStore() -> (PurahWorkspaceStore, TodoPluginState, NotesPluginState) {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_visual_qa"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let todoState = TodoPluginState(
            storage: ScopedPluginStorage(pluginId: "todo.visual.qa", defaults: defaults)
        )
        if let firstId = todoState.todos.first?.id {
            todoState.setDueDate(id: firstId, date: Date().addingTimeInterval(-3600))
        }

        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes.visual.qa", defaults: defaults)
        )
        notesState.text = "# Purah Theme System\n- Declarative `.purahtheme` JSON\n- Crisp typography & surface hierarchy\n- Zero regression on Liquid Native"
        notesState.isPreviewMode = true
        return (store, todoState, notesState)
    }

    private struct StaticManifestProvider: UpdateManifestProviding {
        let release: AppReleaseInfo

        func fetchLatestRelease() async throws -> (data: Data, statusCode: Int) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return (try encoder.encode(release), 200)
        }
    }

    @ViewBuilder
    private func drawerShowcaseColumn(
        pack: PurahThemePack,
        isDark: Bool,
        store: PurahWorkspaceStore,
        todoState: TodoPluginState,
        notesState: NotesPluginState
    ) -> some View {
        let scheme: ColorScheme = isDark ? .dark : .light
        let tokens = PurahSurfaceTokens(themePack: pack, colorScheme: scheme)
        let drawerShape = PurahDrawerShape.composite(
            edge: .right,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )
        let todoAccent = Color(
            hex: pack.resolvedVariant(forDark: isDark).podPalette["todo"]
                ?? pack.resolvedVariant(forDark: isDark).primaryAccentHex
        )
        let notesAccent = Color(
            hex: pack.resolvedVariant(forDark: isDark).podPalette["notes"]
                ?? pack.resolvedVariant(forDark: isDark).primaryAccentHex
        )

        VStack(alignment: .leading, spacing: 14) {
            Text(pack.name)
                .font(tokens.displayFont(size: 14, weight: .bold))
                .tracking(tokens.titleTracking)
                .foregroundColor(tokens.hudPrimaryInk)

            // Todo Drawer Sample
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(todoAccent.adaptiveInk(for: scheme))
                    Text("Todo")
                        .font(tokens.displayFont(size: 12, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(tokens.hudPrimaryInk)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)

                TodoDrawerView(state: todoState, store: store)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
            .frame(width: 310, height: 260)
            .liquidDrawerBackground(shape: drawerShape, accentColor: todoAccent)

            // Notes Drawer Sample
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "note.text")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(notesAccent.adaptiveInk(for: scheme))
                    Text("Quick Notes")
                        .font(tokens.displayFont(size: 12, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(tokens.hudPrimaryInk)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)

                QuickNoteDrawerView(state: notesState, store: store)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
            .frame(width: 310, height: 260)
            .liquidDrawerBackground(shape: drawerShape, accentColor: notesAccent)
        }
        .padding(14)
        .background(tokens.surface0)
        .fontDesign(tokens.fontDesign)
        .tint(tokens.primaryAccent)
    }

    @Test("Capture 4-theme Dark & Light visual QA screenshots when PURAH_CAPTURE_SNAPSHOTS=1")
    func testCaptureVisualQASnapshots() throws {
        guard Self.shouldCapture else { return }

        let dir = try outputDirectory()
        let theme = ThemeManager.shared
        let originalId = theme.activeThemePackId
        let originalMono = theme.forceMonochromePods
        defer {
            theme.forceMonochromePods = originalMono
            theme.selectThemePack(id: originalId)
        }
        theme.forceMonochromePods = false

        let (store, todoState, notesState) = makePopulatedStore()

        // 1-3. Market Themes across Liquid Native Dark, Sheikah Slate Dark, Daylight Paper Light
        theme.selectThemePack(id: "liquid-native")
        try renderPNG(
            PluginMarketplaceView(store: store, segment: .constant(.themes))
                .fontDesign(PurahSurfaceTokens(colorScheme: .dark).fontDesign)
                .tint(PurahSurfaceTokens(colorScheme: .dark).primaryAccent),
            size: CGSize(width: 820, height: 680),
            isDark: true,
            to: dir.appendingPathComponent("01_market_themes_dark_liquid.png")
        )

        theme.selectThemePack(id: "sheikah-slate")
        try renderPNG(
            PluginMarketplaceView(store: store, segment: .constant(.themes))
                .fontDesign(PurahSurfaceTokens(colorScheme: .dark).fontDesign)
                .tint(PurahSurfaceTokens(colorScheme: .dark).primaryAccent),
            size: CGSize(width: 820, height: 680),
            isDark: true,
            to: dir.appendingPathComponent("02_market_themes_dark_sheikah.png")
        )

        theme.selectThemePack(id: "daylight-paper")
        try renderPNG(
            PluginMarketplaceView(store: store, segment: .constant(.themes))
                .fontDesign(PurahSurfaceTokens(colorScheme: .light).fontDesign)
                .tint(PurahSurfaceTokens(colorScheme: .light).primaryAccent),
            size: CGSize(width: 820, height: 680),
            isDark: false,
            to: dir.appendingPathComponent("03_market_themes_light_paper.png")
        )

        // 4-5. Full PreferencesView (Sidebar + General) in Obsidian Mono Dark & Daylight Paper Light
        theme.selectThemePack(id: "obsidian-mono")
        try renderPNG(
            PreferencesView(store: store, initialTab: .general),
            size: CGSize(width: 1000, height: 740),
            isDark: true,
            to: dir.appendingPathComponent("04_settings_general_dark_obsidian.png")
        )

        theme.selectThemePack(id: "daylight-paper")
        try renderPNG(
            PreferencesView(store: store, initialTab: .general),
            size: CGSize(width: 1000, height: 740),
            isDark: false,
            to: dir.appendingPathComponent("05_settings_general_light_paper.png")
        )

        // 6-9. Per-theme Drawer Pair renders (Todo + Notes) in Dark & Light so ThemeManager.shared matches each pack cleanly
        for pack in BuiltInThemePacks.all {
            theme.selectThemePack(id: pack.id)
            try renderPNG(
                drawerShowcaseColumn(
                    pack: pack,
                    isDark: true,
                    store: store,
                    todoState: todoState,
                    notesState: notesState
                ),
                size: CGSize(width: 340, height: 615),
                isDark: true,
                to: dir.appendingPathComponent("06_drawers_dark_\(pack.id).png")
            )
            try renderPNG(
                drawerShowcaseColumn(
                    pack: pack,
                    isDark: false,
                    store: store,
                    todoState: todoState,
                    notesState: notesState
                ),
                size: CGSize(width: 340, height: 615),
                isDark: false,
                to: dir.appendingPathComponent("07_drawers_light_\(pack.id).png")
            )
        }

        // 8-9. Quick Notes Settings (Editor Typography card) in Daylight Paper Light & Sheikah Slate Dark
        theme.selectThemePack(id: "daylight-paper")
        try renderPNG(
            PreferencesView(store: store, initialTab: .general, initialPluginId: "notes"),
            size: CGSize(width: 1000, height: 740),
            isDark: false,
            to: dir.appendingPathComponent("08_notes_settings_light_paper.png")
        )

        theme.selectThemePack(id: "sheikah-slate")
        try renderPNG(
            PreferencesView(store: store, initialTab: .general, initialPluginId: "notes"),
            size: CGSize(width: 1000, height: 740),
            isDark: true,
            to: dir.appendingPathComponent("09_notes_settings_dark_sheikah.png")
        )
    }

    @Test("Capture Updater dialog in Liquid Dark & Light when PURAH_CAPTURE_SNAPSHOTS=1")
    func testCaptureUpdaterDialog() throws {
        guard Self.shouldCapture else { return }

        let dir = try outputDirectory()
        let theme = ThemeManager.shared
        let originalId = theme.activeThemePackId
        defer { theme.selectThemePack(id: originalId) }
        theme.selectThemePack(id: "liquid-native")

        let release = AppReleaseInfo(
            version: "0.9.5",
            releaseDate: Date(),
            releaseNotes: """
            ## What's New
            - Theme the updater dialog
            - Reusable checkbox and keycap controls
            """,
            downloadURL: URL(string: "https://example.com/Purah-0.9.5.zip")!,
            sha256: String(repeating: "a", count: 64)
        )
        let defaults = TestDefaults.make(TestDefaults.uniqueName("updater_visual_qa"))
        let updater = AppUpdaterManager(
            currentVersion: "0.9.4",
            manifestProvider: StaticManifestProvider(release: release),
            expectedTeamIdentifier: "PURAHTEST",
            defaults: defaults
        )
        updater.state = .updateAvailable(release)

        try renderPNG(
            AppUpdateDialogView(updater: updater, onClose: {}),
            size: CGSize(width: 480, height: 440),
            isDark: true,
            to: dir.appendingPathComponent("10_updater_dark_liquid.png")
        )
        try renderPNG(
            AppUpdateDialogView(updater: updater, onClose: {}),
            size: CGSize(width: 480, height: 440),
            isDark: false,
            to: dir.appendingPathComponent("11_updater_light_liquid.png")
        )
    }

    @Test("Capture Markdown emphasis in the preview and editor when PURAH_CAPTURE_SNAPSHOTS=1")
    func testCaptureMarkdownEmphasis() throws {
        guard Self.shouldCapture else { return }

        let dir = try outputDirectory()
        let theme = ThemeManager.shared
        let originalId = theme.activeThemePackId
        defer { theme.selectThemePack(id: originalId) }

        let markdown = """
        Normal text, **bold text**, *italic text*, and `inline code`.

        > A quoted line should sit behind the accent rail.

        - [ ] checklist item with **bold**
        - [x] done item

        ```zsh
        # comment should be dim and slanted
        export PATH="$HOME/.local/bin:$PATH"
        eval "$(zoxide init zsh)"
        ```
        """

        for (index, themeId) in ["liquid-native", "daylight-paper"].enumerated() {
            theme.selectThemePack(id: themeId)
            let isDark = themeId == "liquid-native"
            let tokens = PurahSurfaceTokens(colorScheme: isDark ? .dark : .light)
            let accent = tokens.primaryAccent
            let typography = NotesEditorTypography.resolve(
                tokens: tokens,
                overrideFontFamily: nil,
                bodySize: 11.5
            )

            try renderPNG(
                VStack(alignment: .leading, spacing: 10) {
                    Text("PREVIEW")
                        .font(tokens.monoFont(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                    InteractiveMarkdownPreviewView(
                        markdown: markdown,
                        fontSize: 11.5,
                        accentColor: accent,
                        showsScrollToBottomButton: false,
                        onToggleChecklist: { _ in }
                    )
                    .frame(height: 180)

                    Text("EDITOR")
                        .font(tokens.monoFont(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                    NotesMarkdownEditorView(
                        text: markdown,
                        accentColor: accent,
                        onTextChange: { _ in },
                        typography: typography
                    )
                    .frame(height: 180)
                }
                .padding(12)
                .background(tokens.surface0)
                .tint(accent),
                size: CGSize(width: 460, height: 620),
                isDark: isDark,
                to: dir.appendingPathComponent("13_markdown_emphasis_\(index)_\(themeId).png")
            )
        }
    }
}
