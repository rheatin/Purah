// Tests/PurahCoreTests/LocalizationTests.swift
import Testing
import Foundation
@testable import PurahCore

@Suite("Localization Engine Tests", .serialized)
@MainActor
struct LocalizationTests {
    @Test("Translates keys to English correctly")
    @MainActor
    func testTranslation() {
        let loc = TestDefaults.makeLocalizationManager("localizationtests")

        loc.currentLanguage = .english
        #expect(loc.localized("app.name") == "Purah Pad")
        #expect(loc.localized("menu.autoLayout") == "Magic Ergonomics Auto-Layout")
    }

    @Test("Legacy PodPreset strings are gone; the key itself falls through")
    @MainActor
    func testLegacyPresetKeysRemoved() {
        let loc = TestDefaults.makeLocalizationManager("localizationtests")
        loc.currentLanguage = .english
        // `PodPreset` was sunset in favour of Live Rail Sculptor and Magic
        // Auto-Layout. The leftover strings must not creep back in.
        #expect(loc.localized("preset.balanced.title") == "preset.balanced.title")
        #expect(loc.localized("preset.sprint.desc") == "preset.sprint.desc")
    }

    @Test("Fallbacks to key when missing")
    @MainActor
    func testFallback() {
        let loc = TestDefaults.makeLocalizationManager("localizationtests")
        #expect(loc.localized("unknown.key") == "unknown.key")
    }

    @Test("Translates notes.tips.table across all supported languages")
    @MainActor
    func testTableTipsLocalization() {
        let loc = TestDefaults.makeLocalizationManager("localizationtests")

        loc.currentLanguage = .english
        #expect(loc.localized("notes.tips.table") == "Table")

        loc.currentLanguage = .chinese
        #expect(loc.localized("notes.tips.table") == "表格")

        loc.currentLanguage = .traditionalChinese
        #expect(loc.localized("notes.tips.table") == "表格")
    }

    @Test("Every language table is a subset of English, never a superset")
    func testNoOrphanTranslations() {
        let loc = TestDefaults.makeLocalizationManager("localizationtests")
        // The fallback chain is target language → English → the key itself, so
        // a key that exists only in a non-English table is unreachable dead
        // weight: nothing can ever ask for it in a language that lacks it.
        // English is therefore the vocabulary, and every other table has to be
        // drawn from it.
        let english = Set(LocalizationManager.keys(for: .english))
        #expect(!english.isEmpty)
        for language in AppLanguage.allCases where language != .system && language != .english {
            let orphans = Set(LocalizationManager.keys(for: language)).subtracting(english)
            #expect(orphans.isEmpty, "\(language.rawValue) defines keys English lacks: \(orphans.sorted())")
        }
        // `localizedLanguage` resolves `.system` through the host locale, so it
        // must always land on a table that exists.
        loc.currentLanguage = .system
        #expect(!LocalizationManager.keys(for: loc.resolvedLanguage).isEmpty)
    }

    @Test("A key added to English is translated everywhere, or explicitly listed")
    func testTranslationCoverage() {
        // Simplified Chinese is a complete translation and must stay at parity.
        let english = Set(LocalizationManager.keys(for: .english))
        let chinese = Set(LocalizationManager.keys(for: .chinese))
        #expect(english == chinese, "Simplified Chinese is a complete translation and must stay in sync")

        // The remaining languages are intentionally partial, so parity cannot
        // be asserted — but the *size* of each gap is a decision, not an
        // accident. Pin it: a table that silently loses rows (a bad merge, a
        // truncated edit) fails here instead of quietly falling back to English
        // for the missing strings. Raise a number when you add translations;
        // never lower one to make this pass.
        let pinnedCoverage: [AppLanguage: Int] = [
            // 556 - 11: the miniature screen simulator was deleted, taking its
            // seven strings (zone labels, menu-bar mock, sample clock, and the
            // four drag hints its capsules carried) with it; the "always
            // compact idle strips" toggle went with the breathing rewrite; and
            // the two "left/right rail page" labels moved into the module
            // assembly card's page tabs, which need no prose.
            //
            // -46: 108 keys no code, test or run-time interpolation asks for
            // were removed from every table (`layout.presets.*`,
            // `overflow.mode.*`, `notes.folder.*`, `ai.welcome.*`,
            // `clipboard.quota.*`, and the rest of the dead families). The
            // English vocabulary shrank, so a partial translation loses rows in
            // proportion to how much of it it covered.
            // -2: the finished-command strings went with the terminal's rail
            // dot. The notification is the host's pod glow, which names no
            // command, so nothing asks for `terminal.done.*` any more.
            // +2: the onboarding guide now asks before it replaces the layout.
            // +1: the vitals sparkline names its click-to-cycle hint.
            // +8: Traditional Chinese now covers the alert style titles and subtitles.
            // +8: the calendar's Up-Next countdown and Open in Calendar strings.
            // +11: the compact alert card, its channel names, captions and pod suffixes.
            // The partial table below gains those 11 keys plus the three alert style titles.
            // +6: Drop Shelf's Link, Move, undo banner, and failure copy.
            // +1: the shelf's refused-delete warning.
            // +3: the shelf's zone hints; the partial tables also gained the
            // AirDrop title they had been falling back to English for.
            // +4: the Alerts card's per-pod edge style and the calendar's
            // Advance Notice card; -2: the calendar's own toast style and HUD
            // copy, which the Alerts card replaced.
            // +19: the storage inspector now names its three buckets, the
            // clipboard and vitals stores, leftover folders, every destructive
            // consequence, the assets caption, and their actions.
            // +3: the settings rail labels its pod and Purah groups and names
            // the System page.
            // +6: the pod settings page points to Alerts and Storage.
            // +9: Notifications gain their default and per-pod sound controls,
            // and the sound menu now covers all 14 system sounds.
            // +6: the System page gains its subtitle, runtime, disk and store-count copy.
            // +2: the settings rail renames Plugins to Market and adds its subtitle;
            // -1: the deleted plugin sidebar's registered-count line.
            // +3: Quick Notes names its untagged folder and per-tag actions.
            // +3: the System page states what each rail percentage means next.
            // -1: the orphaned plugin-selection hint left with the old sidebar.
            // +23: the Compute, Net/Disk and Power tabs share one sheet
            // grammar, adding their headers, footer sentences and core
            // accessibility labels.
            // +6: the Compute RAM footer drops its "/ total" half when the
            // machine has no swap, and the CPU legend names the thermal state.
            // +3: memory pressure reads in the reader's language too.
            // +9: the Power tab gains its flow and capacity band titles,
            // adapter/system/battery labels, INPUT and DESIGN formats.
            // +1: the CAPACITY legend word for DESIGN, distinct from its
            // format string.
            // +3: the POWER FLOW strip captions under adapter, system and
            // battery.
            // +2: the column footer's "now" and "available %@" span labels.
            // +3: the sampling-interval title, honest caption and seconds label.
            // +285: the table is finished. Every English key now has a
            // Traditional Chinese row, so the pin equals the English table and
            // the only way to fail it is to delete translations.
            // +1: the step-7 caption for a thin build.
            // +4: the spotlight coach bubbles; -1: the retired dock drag hint.
            // +2: the Music drawer's empty-transport state and its button.
            // -6: the page-demo step retired; +1: the mount step's recommended
            // layout shortcut.
            // +2: the onboarding focus frame's Click here / Drag it here.
            // +1: "Hover here" for the two hover targets.
            // -11: the six-step taxonomy (breathing, gate drill, old mount and
            // permission titles) retired with the five task steps.
            // +10: Vitals gains its fan, Wi-Fi and overview machine-facts
            // labels; +1 for the channel label.
            // +1: the DISK band's size-free "boot disk" label.
            // +2: the process page names its live summary and empty state;
            // -1: the old Process Inspector heading folded into Top Processes.
            // +13: the rail callouts the sculptor strip draws during the guide
            // (decompose prompt and toggle, stack source/target/success badges,
            // page hints, empty-rail hint and dock drag hint). They had been
            // referenced by the strip under new key names while only the retired
            // legacy spellings existed, so the rail showed the raw key.
            // +1: music.activatePlayer
            // +1: the shelf's quota warning when starred files alone exceed it.
            // +35: external plugin marketplace scaffold and git install sheets.
            // +6: appearance mode settings card (System / Dark / Light).
            // -11: the Material & Tactility fine-tune panel was retired.
            // +3: Theme IA section title, Switch in General link, and Installed badge.
            // +1: general.appearance.lockedByTheme for single-mode theme lock.
            // +2: market.theme.compilingPackage and market.theme.customRendererBadge for Track 2 theme packages.
            // +1: music.dynamicWave.powerNotice explaining CoreAudio + WindowServer resource usage.
            // +3: podPage.displayMode / .composite / .stepped for localized Rail Display Mode picker.
            // +1: marketplace.restartAndLoad for one-click relaunch on resident dylib replacement.
            // +1: permissions.signingIdentityChanged for the post-migration TCC re-prompt notice.
            // +10: AI workspace context card, its scope note, source names,
            // and the empty-note draft label.
            // +2: the updater dialog's Close and Update & Restart buttons.
            // +19: context menu trilingual strings and AI CLI harness reset control.
            // +10: localized onboarding rig presets including Starter Essentials.
            // +2: bounded clipboard hover preview truncation caption and lineCountPlus label.
            // +4: Vitals process list pause/resume tooltips, paused summary, and paused badge.
            // +1: the updater explains a signing-certificate migration before
            // it downloads anything.
            // +6: Script Runway's per-action timeout selector and the bounded
            // output notice.
            // +5: two-tap destructive confirmation hints, tooltips, and DropShelf cleared toast.
            // +13: localized AccessStatus titles (including .requiresApproval),
            // Privileged Background Service section, Login Items guidance, and
            // Permissions page action/summary copy.
            // +1: vitals.power.hardwareControl.disconnected for daemon failure toasts.
            // +2: vitals.power.chargeAlert.pill and vitals.settings.hardwareControl.subtitle.fanOnly for Macs with read-only SMC charge-limit keys.
            // +12: Quick Notes Markdown table micro-toolbar & context menu actions (row/column insert, delete, alignment, new column header).
            // +2: pinned hover preview MD/RAW toggle tooltips (clipboard.preview.showMarkdown, clipboard.preview.showRaw).
            // +19: Live Rail Sculptor dock preview/revert/tooltips, rail occupancy badge, localized page/rail labels, and pod context menu actions.
            // +154: 100% localization of OnboardingGuideStep (15), OnboardingWorkbenchView across all 5 acts (136), and Todo quick due-date menu (3).
            // +9: Clipboard opt-in password-manager exclusion and pause/resume recording controls.
            // +5: remote Market plugin install progress, success, and error toast strings.
            // +3: Pre-consent native code warning title and Trust & Compile / Trust & Load actions in SecurityConfirmationSheet.
            // +12: Portable .purahbackup export button, actionable unclean-exit alert, and crash-log diagnostics actions.
            // +2: general.display.fullScreenSpaces.title and .subtitle for configurable Full-Screen Spaces overlay support.
            // +41: Phase 6.2 external Markdown folder (11), writable calendar & visibility filters (21), and Todos search / custom due date / list picker (9).
            // +10: Phase 6.1 AI Bridge & Personal Assistant named HTTP profiles, CLI model override, plugin action approval cards, and external plugin context toggles.
            // +30: Phase 6.3 Scripts run history/cwd/handoff (11), Terminal search/scrollback/completion/busy-cd (10), 10-pod Handoff badges/targets/AI copy (8), and dynamic Music player launcher (1).
            // +21: Phase 7.2 multi-track scaffold template picker (5) and per-plugin developer console (16).
            // +3: Phase 7.1 plugin secretField show/hide tooltips and saved badge (plugin.settings.secret.*).
            // +10: PurahThemedDateTimePicker calendar/time navigation tooltips (datetime.picker.*).
            // +18: Phase 8.1 ambient screen perception bar, capture tooltips, auto-sense toggle, and provider capability badges (ai.perception.*, ai.settings.perception.*, ai.settings.capabilities.*).
            // +10: Phase 8.2 collapsible tool trace strip, context-aware skill recommendations, and MCP tool discovery controls (ai.tools.trace.*, ai.skills.suggested.*, ai.settings.mcpDiscover*).
            // +33: Phase 8.3 quiet memory turn receipt with 1-click undo, memory categories, and Settings Personal Memory manager (ai.memory.*, ai.settings.memory.*).
            // +1: Notes editor themed context menu Cut entry (contextMenu.notes.cut).
            // +30: Phase 9.1 universal two-stage CLI capability badges, unified HTTP API / Local CLI provider modes, and three-slot AIModelRouter controls.
            // +22: Phase 9.2 continuous personal assistant timeline, invisible chapter dividers, stateless workflow handoff, and Search & Starred overlay.
            // +9: Phase 9.3 CoALA tri-partite memory type labels, filter pills, and episodic digest metadata.
            // +22: Phase 9.4 continuous timeline maintenance, stepped chip controls, and Calendar/Todo/Notes polish.
            // +1: Phase 9.5 UX simplification (-8 retired maxTokens/capabilities/topbar keys, +9 collapsible Local Skills & input-first role suggestion keys).
            // -39: Silent autonomous background memory subtraction (-29 ai.settings.memory.*, -4 ai.memory.receipt.*, -4 ai.settings.routing memory slot keys, -2 ai.search digest UI keys).
            // +11: Unit 10.3 ambient Subagent activity strip, queued follow-up pill, and timeline result card strings (ai.subagent.*, ai.thread.queued*, ai.thread.clearQueuedHelp).
            // -2: Removed legacy split-drop localization keys (ai.drop.newSessionZone, ai.drop.followUpZone).
            // +18: Phase 10.4 personal assistant live streaming statuses, zero-config welcome CTA, destructive permission badge, and 3-tier execution policy labels.
            // +22: Phase 10.5 Muse/Dots personal assistant polish, localized Apple Intelligence & perception errors, advanced settings disclosure, live subagent follow-up, and action draft closure.
            // +1: Expanded AI composer collapse button tooltip (ai.composer.collapseHelp).
            // +1: Session-scoped HTTP AI reachability failure status (ai.status.unreachable).
            // +48: Wave 1 Living Memory Book, Turn Memory Receipt, .backgroundMemory Settings Slot, and Personal Resonance Echo Pill (incl. ai.resonance.headerExpanded).
            // +16: Wave 1.5 Warp-style Terminal ??? multi-turn diagnostic session card (terminal.diag.*).
            // +11: Wave 2 10-pod AI context mesh sources (shelf, scripts, terminal, music) and 30-min ambient breadcrumb trail controls.
            // +41: Wave 3 Calm Edge Rituals (morning pulse, pre-meeting brief, evening wrap-up) and Zero-Prompt Drop & Paste Triage pills.
            // +25: Wave 4 Living Artifacts & Co-Edited Notes, word-level diff card, Action Plan batch execution, and active-app writeback.
            // +47: Wave 5 Native voice dictation, ⌃⌥A Global Quick-Ask hotkey, and Personal Playbooks.
            // +64: Alma Memory Evolution Wave C (Sleep consolidation preview, 30d Recycle Bin, 3-slot Focus Seeds & Candidate Nuclei, and Incognito thread controls).
            // +3: Recycle Bin manual purge controls (ai.memory.archive.purge, .emptyAll, .confirmEmpty).
            // +1: Eager AI timeline earlier-messages expansion pill (ai.timeline.showEarlier).
            // +3: Honest AI model-not-found error and unavailable model warning copy (ai.error.modelNotFound, ai.model.unavailableHint, ai.model.unavailableTooltip).
            // +2: Mega-message inline expand/collapse buttons in AI timeline (ai.timeline.expandLongMessage, ai.timeline.collapseLongMessage).
            .traditionalChinese: 2280
        ]

        for (language, expected) in pinnedCoverage {
            let actual = LocalizationManager.keys(for: language).count
            #expect(
                actual == expected,
                """
                \(language.rawValue) has \(actual) keys, expected \(expected). \
                If you added translations, update the pin. If they went missing, \
                that is the regression this test exists to catch.
                """
            )
            #expect(
                actual <= english.count,
                "\(language.rawValue) defines keys English lacks — see testNoOrphanTranslations"
            )
        }
    }

    @Test("The AI settings strings resolve in every language, not as raw keys")
    func testAISettingsKeysResolve() {
        let loc = TestDefaults.makeLocalizationManager("localizationtests")
        // These were literal `Text("...")` calls with no table entry at all, so
        // they read as English in every language. A missing key returns the
        // key itself, which is the failure this catches.
        let keys = [
            "ai.settings.appleOnDevice", "ai.settings.executablePath",
            "ai.settings.mcpServers", "ai.settings.aiRoles",
            "ai.settings.retentionPeriod", "ai.settings.secretStoredIn",
        ]
        for language in AppLanguage.allCases where language != .system {
            loc.currentLanguage = language
            for key in keys {
                #expect(loc.localized(key) != key, "\(key) is untranslated in \(language.rawValue)")
            }
        }
        loc.currentLanguage = .chinese
        #expect(loc.localized("ai.settings.mcpServers") == "MCP 服务器")
    }

    @Test("Every alert-card string is translated in every supported language")
    func testAlertCardLocalization() {
        let keys = [
            "interaction.alerts.card",
            "interaction.alerts.master.title",
            "interaction.alerts.ways.title",
            "interaction.alerts.followEachPod",
            "interaction.alerts.channel.railEffect",
            "interaction.alerts.channel.toast",
            "interaction.alerts.channel.sound",
            "interaction.alerts.sound.title",
            "interaction.alerts.pods.sound.follow",
            "interaction.alerts.channels.none.caption",
            "interaction.alerts.pods.caption",
            "interaction.alerts.pods.detail.edgeOnly",
            "interaction.alerts.pods.detail.silent",
            "alert.style.breathingBeacon",
            "alert.style.sonarWave",
            "alert.style.subtleGlow",
        ]

        for language in AppLanguage.allCases where language != .system {
            let table = Set(LocalizationManager.keys(for: language))
            let missing = Set(keys).subtracting(table)
            #expect(missing.isEmpty, "\(language.rawValue) is missing alert strings: \(missing.sorted())")
        }

        let loc = TestDefaults.makeLocalizationManager("localizationtests")
        for language in AppLanguage.allCases where language != .system {
            loc.currentLanguage = language
            for key in keys {
                #expect(!loc.localized(key).contains("!"), "\(key) uses an exclamation mark in \(language.rawValue)")
            }
        }
    }

    @Test("The Freeze Rails menu item and HUD read Chinese in Chinese")
    func testFreezeStringsLocalized() {
        // Both were hardcoded English in AppDelegate and TransientHUDController,
        // so clicking the menu bar item answered in English under every
        // language. Pinning the Chinese values catches the other failure too: a
        // mistyped key falls back to English and looks identical to the bug.
        let loc = TestDefaults.makeLocalizationManager("localizationtests")
        let saved = loc.currentLanguage
        defer { loc.currentLanguage = saved }

        let keys = ["menu.freezeRails", "menu.unfreezeRails", "hud.railsFrozen", "hud.railsActive"]
        for key in keys {
            #expect(loc.localized(key) != key, "\(key) is missing from the English table")
        }

        loc.currentLanguage = .chinese
        #expect(loc.localized("menu.freezeRails") == "冻结边缘轨")
        #expect(loc.localized("menu.unfreezeRails") == "解冻边缘轨")
        for key in keys {
            #expect(loc.localized(key) != EnglishFor(key), "\(key) still reads as English in zh-Hans")
        }
    }

    /// The English text for a key, for comparing across languages.
    private func EnglishFor(_ key: String) -> String {
        let loc = TestDefaults.makeLocalizationManager("localizationtests")
        loc.currentLanguage = .english
        return loc.localized(key)
    }

    @Test("Every UI-facing key used in source exists in the tables")
    func testNoMissingKeys() {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let english = Set(LocalizationManager.keys(for: .english))
        var unregistered: [String] = []
        for plugin in ["PurahUI", "PurahApp"] {
            let root = dir.appendingPathComponent(plugin)
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" {
                guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
                // `"some.key".localized` and `String(format: "some.key".localized, ...)`
                for match in source.matches(of: /"([a-z][A-Za-z0-9]*(?:\.[A-Za-z0-9]+)+)"\.localized/) {
                    let key = String(match.output.1)
                    if !english.contains(key) { unregistered.append("\(key) in \((file.path as NSString).lastPathComponent)") }
                }
            }
        }
        #expect(unregistered.isEmpty, "Keys used in the UI but absent from the tables: \(unregistered.sorted())")
    }

    @Test("`String(format:)` never doubles an integer with %@")
    func testNoObjectSpecifierForInteger() {
        // `String(format:)` hands `%@` to `objc_opt_respondsToSelector`, so a
        // Swift `Int` arrives as a raw pointer. `clipboard.imageMeta` read
        // "... %@ KB" while the caller passed `bytes / 1024`; rendering an
        // image item in the Clipboard drawer then dereferenced address 0x23
        // and killed the process (SIGSEGV, EXC_BAD_ACCESS).
        //
        // The specifier count matched the argument count, which is why the
        // other checks were happy — only the *type* was wrong. `%d` for
        // integers, `%@` for anything that would bridge to NSString.
        //
        // Arguments are located by walking bracket depth rather than with a
        // regex: `max(bytes / 1024, 1)` nests commas, and a `[^)]*` capture
        // stops at the inner paren and shifts every later argument by one.
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let manager = LocalizationManager.shared
        var offenders: [String] = []
        var scanned = 0

        for plugin in ["PurahUI", "PurahApp"] {
            let root = dir.appendingPathComponent(plugin)
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" {
                guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
                for call in source.matches(of: /String\(format:\s*"([A-Za-z][\w.]+)"\.localized\s*,/) {
                    let key = String(call.output.1)
                    let format = manager.localized(key)
                    // Note: `#/%(?:%@|%d)/#` silently matches nothing in Swift's Regex,
                    // while the same alternation written as `#/%(?:d|@)/#` works.
                    // Matching the specifier letter as a character class sidesteps
                    // that without needing to explain it at the call site.
                    let specs = format.matches(of: #/%(?:@|[dfsluiu])/#).map { String($0.output) }
                    guard specs.contains("%@") else { continue }
                    scanned += 1

                    let rest = source[call.range.upperBound...]
                    for (index, arg) in Self.splitTopLevelArguments(rest).enumerated() {
                        guard index < specs.count, specs[index] == "%@" else { continue }
                        let a = arg.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard Self.looksNumeric(a) else { continue }
                        offenders.append("\(key) ← \(a)  [\(file.lastPathComponent)]")
                    }
                }
            }
        }
        #expect(scanned > 0, "Scanner found no %@ call sites — the pattern has drifted")
        #expect(offenders.isEmpty, "Integer fed to %@: \(offenders.sorted())")
    }


    /// True only for expressions that obviously yield a number.
    ///
    /// Deliberately conservative: `pod.name`, `snippet`, `error` and the rest of
    /// the sixty-odd identifiers passed to `%@` are all Strings and all correct.
    /// Flagging bare identifiers would produce a wall of false positives that
    /// trains everyone to ignore the test. The crash came from arithmetic and
    /// integer narrowing, so that is what is matched.
    static func looksNumeric(_ arg: String) -> Bool {
        if arg.hasPrefix("\\(") || arg.contains("\"") || arg.hasPrefix("String(") { return false }
        let numericCalls = ["max(", "min(", "abs(", "Int(", "UInt(", "Double(", "Float(", "CGFloat("]
        if numericCalls.contains(where: { arg.hasPrefix($0) }) { return true }
        if arg.contains(".count") || arg.contains(".rawValue") || arg.contains(".pageIndex") { return true }
        // Bare arithmetic: `bytes / 1024`, `a + b`, `x * 2`.
        if arg.range(of: #"[A-Za-z0-9_.)]\s*[-+*/]\s*[A-Za-z0-9_(]"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// Splits `a, b, f(x, y))` into `["a", "b", "f(x, y)"]`, stopping at the
    /// paren that closes the enclosing call.
    static func splitTopLevelArguments(_ text: Substring) -> [String] {
        var args: [String] = []
        var depth = 0
        var current = ""
        for ch in text {
            switch ch {
            case "(", "[", "{":
                depth += 1
                current.append(ch)
            case ")", "]", "}":
                if depth == 0 { args.append(current); return args.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
                depth -= 1
                current.append(ch)
            case "," where depth == 0:
                args.append(current)
                current = ""
            case "\n" where depth == 0:
                args.append(current)
                return args.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            default:
                current.append(ch)
            }
        }
        args.append(current)
        return args.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    @Test("LocalizationManager persists currentLanguage to its own UserDefaults")
    @MainActor
    func testLanguagePersistence() {
        let suite = TestDefaults.uniqueName("localization_language_persistence")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // An injected suite, not the shared defaults: switching the language
        // here must not change the app the person is actually running.
        let manager = LocalizationManager(userDefaults: defaults)
        manager.currentLanguage = .traditionalChinese
        #expect(defaults.string(forKey: "purah.appLanguage") == "zh-Hant")
        #expect(LocalizationManager(userDefaults: defaults).currentLanguage == .traditionalChinese)

        // A value from a removed language (or garbage) resolves to `.system`
        // and is written back, so the picker shows "System Default" rather
        // than a value the enum can no longer represent.
        for removed in ["ja", "fr", "not-a-language"] {
            defaults.set(removed, forKey: "purah.appLanguage")
            let fresh = LocalizationManager(userDefaults: defaults)
            #expect(fresh.currentLanguage == .system)
            #expect(defaults.string(forKey: "purah.appLanguage") == "system")
            #expect(LocalizationManager(userDefaults: defaults).currentLanguage == .system)
        }
    }

    @Test("Every offered language meets the picker's coverage contract")
    @MainActor
    func testOfferedLanguageCoverage() {
        let english = Set(LocalizationManager.keys(for: .english))
        #expect(!english.isEmpty)

        for language in AppLanguage.allCases where language != .system {
            let keys = Set(LocalizationManager.keys(for: language))
            #expect(!keys.isEmpty, "\(language.rawValue) is offered with no table")
            let orphans = keys.subtracting(english)
            #expect(
                orphans.isEmpty,
                "\(language.rawValue) defines keys English lacks: \(orphans.sorted())"
            )
        }

        for complete in [AppLanguage.english, .chinese] {
            let missing = english.subtracting(Set(LocalizationManager.keys(for: complete)))
            #expect(
                missing.isEmpty,
                """
                \(complete.rawValue) is missing \(missing.count) keys; \
                first ten: \(missing.sorted().prefix(10))
                """
            )
        }

        // Traditional Chinese is finished, so the contract it has to meet is
        // the same one English and Simplified Chinese meet: nothing missing.
        let traditional = Set(LocalizationManager.keys(for: .traditionalChinese))
        let missing = english.subtracting(traditional)
        #expect(
            missing.isEmpty,
            """
            zh-Hant covers \(traditional.count)/\(english.count), \
            missing \(missing.count) keys; \
            first ten: \(missing.sorted().prefix(10))
            """
        )
    }

    @Test("LocalizationManager persists language preference to injected UserDefaults without touching standard")
    @MainActor
    func testIsolatedUserDefaultsInjectionAndTypedFormat() {
        let suiteName = "purah.test.l10n.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let loc = LocalizationManager(userDefaults: defaults)
        loc.currentLanguage = .chinese
        #expect(defaults.string(forKey: "purah.appLanguage") == AppLanguage.chinese.rawValue)

        let reloaded = LocalizationManager(userDefaults: defaults)
        #expect(reloaded.currentLanguage == .chinese)
        #expect(reloaded.formatted("calendar.eventCount", int: 4).contains("4"))
        #expect(reloaded.formatted("hud.railsFrozen", string: "⌥⇥").contains("⌥⇥"))
    }

    @Test("System locale change notification bumps observable localeRevision synchronously on main actor")
    @MainActor
    func testLocaleChangeNotificationBumpsRevision() {
        let suiteName = "purah.test.l10n.notify.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let loc = LocalizationManager(userDefaults: defaults)
        loc.currentLanguage = .system
        let before = loc.localeRevision

        NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        #expect(loc.localeRevision == before + 1)
    }

    @Test("OnboardingWorkbenchView contains zero hardcoded CJK characters")
    func testOnboardingWorkbenchContainsZeroHardcodedCJK() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahUI/Settings/OnboardingWorkbenchView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let isCJK: (Unicode.Scalar) -> Bool = { scalar in
            switch scalar.value {
            case 0x3000...0x303F, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xFF00...0xFFEF:
                return true
            default:
                return false
            }
        }
        var offenders: [String] = []
        for (index, line) in source.components(separatedBy: .newlines).enumerated() {
            if line.unicodeScalars.contains(where: isCJK) {
                offenders.append("L\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(
            offenders.isEmpty,
            "OnboardingWorkbenchView.swift must route all strings through LocalizationManager (zero hardcoded CJK): \(offenders.prefix(10))"
        )
    }

    @Test("OnboardingGuideStep and Todo quick due-date strings resolve across en, zh-Hans, and zh-Hant")
    @MainActor
    func testOnboardingAndTodoDueDateLocalization() {
        let saved = LocalizationManager.shared.currentLanguage
        defer { LocalizationManager.shared.currentLanguage = saved }

        let dueKeys = ["todo.due.today18", "todo.due.tomorrow09", "todo.due.clear"]
        for language in [AppLanguage.english, .chinese, .traditionalChinese] {
            LocalizationManager.shared.currentLanguage = language
            for step in OnboardingGuideStep.allCases {
                #expect(!step.shortTitle.isEmpty && !step.shortTitle.hasPrefix("onboarding.step."))
                #expect(!step.title.isEmpty && !step.title.hasPrefix("onboarding.step."))
                #expect(!step.subtitle.isEmpty && !step.subtitle.hasPrefix("onboarding.step."))
                #expect(!step.badge.isEmpty && !step.badge.hasPrefix("onboarding."))
            }
            for key in dueKeys {
                let value = LocalizationManager.shared.localized(key)
                #expect(value != key, "\(key) missing in \(language.rawValue)")
            }
        }

        LocalizationManager.shared.currentLanguage = .english
        #expect(OnboardingGuideStep.feelTheEdge.shortTitle == "1. Feel the Edge")
        #expect(LocalizationManager.shared.localized("todo.due.today18") == "Due Today (18:00)")

        LocalizationManager.shared.currentLanguage = .chinese
        #expect(OnboardingGuideStep.feelTheEdge.shortTitle == "1. 边缘唤醒")
        #expect(LocalizationManager.shared.localized("todo.due.today18") == "今天截止 (18:00)")

        LocalizationManager.shared.currentLanguage = .traditionalChinese
        #expect(OnboardingGuideStep.feelTheEdge.shortTitle == "1. 邊緣喚醒")
        #expect(LocalizationManager.shared.localized("todo.due.clear") == "清除截止日期")
    }
}
