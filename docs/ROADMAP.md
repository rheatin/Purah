# Purah Road Map

The order below is not "what would be fun to build". It is the order in which
things stop a stranger from using Purah, then stop them from trusting it, then
stop them from keeping it.

Last reviewed: 2026-12-17 (v0.10.9)

---

## Where the product stands

| Area | State |
|---|---|
| Features | 10 built-in plugins (`Vitals` + hardened `PurahSMCHelper` via shared `PurahSMCProtocol`, folder-backed `Notes` with editable Markdown tables and inline images, Perl-free fallback `Music`, `Shelf`, login-shell concurrent `Scripts`, writable `Calendar` with per-calendar filters, full-CRUD `Todos`, shortcut/OSC-7/Bash+Fish `Terminal`, opt-in privacy `Clipboard`, and personal-assistant `AI` with two-stage `CLITemplateProbe`, three-slot `AIModelRouter`, input-first `AIAssistantThreadView` timeline with `RoleIntentSuggester` and `AIChapterBoundaryReason`, `AmbientPerceptionService`, `PurahMCPClient`, `AIToolOrchestrator`, `AISessionTranscriptStore`, namespaced tri-partite SQLite FTS5 `PersonalMemoryStore`, prompt-cache prefix stability, multi-turn Apple Intelligence, keyless loopback and named HTTP profiles, and `PurahPluginAIBridge`), 4 built-in themes, 3-zone Sculptor snapping, full 10-pod Cross-Pod Handoff with rail drag badges, configurable `.fullScreenAuxiliary` Spaces, `purah://` URL scheme, and native `AppIntents` |
| Quality | 1,844 tests across 199 suites, Swift 6 strict concurrency with warnings-as-errors, zero-exemption test isolation guardrail (all 156 bare store calls eliminated), `PurahWorkspaceStore.swift` decomposed from 4,617 LOC to 391 LOC (-91.5%), `PurahSMCProtocol` and mock multi-display CI tests, and live-service CI `PerformanceBudgetTests` (+0.10% idle CPU, 0.05ms median MainActor hop) |
| Distribution | Apple Silicon only. Pinned self-signed certificate (`SigningIdentity.lock`), distributed via self-hosted Homebrew tap (`rheatin/tap/purah`). Ed25519 `ManifestSignatureVerifier` supports signed `release-info.json` & `catalog.json`. Long-term no Apple Developer ID ($99/yr) |
| Ecosystem | Versioned zero-dependency SwiftPM SDK (`Packages/PurahPluginSDK`), Track 1 off-MainActor JS runtime (domain-allowlisted `fetch`, scheme-allowlisted `openURL`, `setAlert`, `secretField`, 7 rich declarative UI primitives, `.purahplugin` packaging, hot-reload watcher, 5 curated starter JS plugins + `scripts/validate_market_catalog.py`), Track 2 out-of-process `PurahPluginHost` crash/privilege isolation, multi-track scaffold generator, wired remote Market plugin installer, and per-plugin Developer Console |
| Trust | Static `manifest.json` pre-consent before any `swift build`/`dlopen` (Pods, Track 2 Themes, Rebuilds), immutable SHA-256 `0444` dylib staging in both `PluginDynamicLoader` & `ThemeDynamicLoader`, fail-closed explicit preference allowlist in `PurahConfigBackupManager` + portable `.purahbackup` archive, `audit_token_t` + SHA-256 auth in `PurahSMCHelper`, and Ed25519 manifest signature verification |
| Localization | `en`, `zh-Hans`, and `zh-Hant` (1,749 keys each) 100% synced and pinned by `LocalizationTests`, including all 5 acts of `OnboardingWorkbenchView` (guarded against hardcoded CJK) |
| Resources | ~33–46 MB idle `phys_footprint`, +0.10% live-service idle CPU, 0.05ms median MainActor hop. `HardwareVitalsService` 1Hz IOKit/SMC/CoreWLAN probes offloaded to non-main actor `VitalsHardwareProbeWorker`; idle Music 2s heartbeat paused when no player runs; ScriptRunway `TimelineView` capped at 30Hz |
| Diagnostics | Async-signal-safe local crash reporter with UTC timestamps & size rotation (`crash-log.txt`, never uploaded), surfaced directly in `DiagnosticReportView` with Clear / Reveal `.ips` / 1-click Report on GitHub, actionable `LaunchHealthMarker` alerts, per-plugin `PluginDiagnosticConsole`, and `runway.lastOutput` redaction |

---

## Phase 0 — Blockers. Ship nothing public until these are done

- [x] **0.1 Distribution without Gatekeeper** — decided 2026-10-30 (confirmed
      long-term 2026-12-16): a self-hosted Homebrew tap instead of the $99
      Developer ID, and it is live: `brew install --cask rheatin/tap/purah`.
      `release.sh` writes `dist/purah.rb` on every release and verifies the
      generated cask download and checksum. Notarization is explicitly out of
      scope (see **Explicitly not doing** below).
- [x] **0.2 First launch for someone who is not the author** —
      a denied pod used to look identical to an empty one; Calendar and Todo now
      say which it is and offer the grant in place. Decided the open question
      the same day: onboarding **does** ask, but only at the end, in one panel
      with one row per permission an installed plugin declares. Each row is its
      own click, because each one raises its own macOS sheet. Skipping costs
      exactly those features and nothing else. The panel and the settings
      matrix read the same `PermissionInventory`, so neither can list a
      permission the other misses.
- [x] **0.3 Failure visibility** —
      a failed in-place update is reported at the next launch
      (`UpdateInstallMarker`); an abnormal exit is reported at the next launch
      (`LaunchHealthMarker`, added in this release). Both point at the
      diagnostic log.
- [x] **0.4 Update channel** —
      the release manifest is read from the release CDN rather than the
      rate-limited API; a stuck check can no longer spin forever (deadline +
      generation guard); a failed check offers a retry.

## Phase 1 — Making it safe to install

- [x] **1.1 Install-time permission consent** — completed: sideloading local
      Swift Packages, prebuilt `.dylib`s, and cloned Git repositories now
      compiles/loads into memory for staging (`compileAndLoadForReview`) and
      presents `SecurityConfirmationSheet` for full permission and risk review
      before registration, persistence, or rail mounting. Canceling unloads the
      handle cleanly without leaving records in `PluginRegistry` or
      `marketManager`.
- [x] **1.2 Third-party plugin lifecycle** — completed: `PluginDynamicLoader`
      persists and clears source `packagePath` in `purah.dynamicPluginPackagePaths`.
      Installed third-party plugin cards in `PluginMarketplaceView` and rows in
      `PluginStorageInspectorView` provide a direct "Rebuild / Update" action
      (executing `git pull --ff-only` if a `.git` directory exists and recompiling
      in place). Added "Install from Git URL..." with automated cloning into
      `~/Library/Application Support/Purah/InstalledPlugins/` and review.
- [x] **1.3 Marketplace catalog & install flows** — completed:
      `PluginCatalogService.catalogURL` now points to the live
      [`rheatin/Purah-Market`](https://github.com/rheatin/Purah-Market)
      registry (`catalog.json`) with `ReleaseMirror` failover and `SHA-256`
      digest verification (hosting **Obsidian Mono** as the official example
      theme). `PluginMarketplaceView` also promotes first-class actions for
      "Load Package / .dylib...", "Install from Git URL...", and
      "Create Plugin Template...".
- [x] **1.4 Plugin scaffold** — completed: `PurahPluginScaffoldGenerator`
      generates a buildable, loadable Swift 6 dynamic library package targeting
      macOS 14 with C-ABI entry points and zero-dependency SDK. Wired to a
      tactile configuration sheet in `PluginMarketplaceView` with one-click
      generation, "Reveal in Finder", and immediate compilation.

## Phase 2 — Making it worth keeping

- [x] **2.1 Energy and memory budget (CI regression gate)** — completed: Phase 1
      & Phase 2 hardening removed `TimelineView` from the Music visualizer,
      added O(1) surface-token and layout-revision caching, isolated 1Hz
      Vitals/Music observation from rail/window shells, and power-gated the
      CoreAudio live tap. CI (`.github/workflows/ci.yml`) now runs a dedicated
      isolated `MemoryFootprintTests` + `PerformanceBudgetTests` gate measuring
      `phys_footprint` (never `ps` RSS) on every PR and push to `main`.
- [x] **2.2 Localization** — completed: incomplete partial locales (`es`, `ja`,
      `ko`, `fr`, `de`) were dropped so Purah ships only 100% complete
      languages (`en`, `zh-Hans`, `zh-Hant`), including themed context menus and
      onboarding presets, enforced in CI by `LocalizationTests`.
- [x] **2.3 Defaults for strangers** — completed: onboarding now leads with a
      localized 5-pod **Starter** preset (`Notes`, `Clipboard`, `Todos`,
      `Music`, `AI` on page 0) so first-run rails are legible before personal,
      while keeping **Full Workspace** (all 10 pods) and **Custom** one click
      away.

## Phase 3 — Growth

- [x] **3.1 URL scheme & native AppIntents automation** — completed: `purah://`
      URL scheme (`PurahURLCommand`) supports `open/<pod>`, `close`,
      `toggle-freeze`, `settings/<tab>`, `note/new`, `ai/ask` (safe composer
      prefill by default, opt-in `send=true`), `profile/<name>`, and
      `theme/<id>`. Native macOS 14+ `AppIntents` (`PurahAppIntents.swift` +
      `PurahAppShortcutsProvider`) expose Shortcuts & Spotlight actions sharing
      the same typed router, alongside 2-click mouse-first Profile & Theme
      quick-switchers in the status bar menu.
- [x] **3.2 Rail & menu accessibility pass** — completed: composite and stepped
      rail bars expose VoiceOver labels, expanded/collapsed state, hints, and
      activation actions; themed dropdowns and context menus share full
      arrow-key, Enter/Space, submenu, and Escape keyboard navigation.
- [x] **3.3 Cross-Pod Handoff & clean ABI v1** — completed: external plugin ABI
      purified to a single clean generation `1` (`1...1`, legacy duplicate
      symbols removed) with additive `handoff.receive` / `handoff.send` support
      for built-in Swift, C-ABI `.dylib`, and JS plugins. Clipboard, Drop Shelf,
      Quick Notes, Terminal, Todos, AI, and any Market plugin declaring
      `handoffTargets` participate in right-click "Send to…" submenus (zero
      extra resting buttons) and edge rail-bar drag-and-drop.
- [ ] **3.4 Community plugin directory** — expand `Purah-Market` beyond the
      official example theme (`obsidian-mono`) with curated community plugins
      and themes.
- [x] **3.5 Maintenance hardening (v0.10.3)** — completed: `release-info.json`
      may carry per-language `localizedReleaseNotes` (`en`, `zh-Hans`,
      `zh-Hant`) with a language fallback chain, and `release.sh` gained
      `--notes-en-file` / `--notes-zh-file` / `--notes-zh-hant-file`. Script
      Runway actions choose their own timeout (15s / 60s / 5m / no limit) and a
      flooded command reports truncated output instead of presenting its last
      four lines as the whole run. A toast pauses its auto-dismiss while the
      pointer is over it, without giving up click-through. The three largest
      files were split with no behavior change: `PurahWorkspaceStore` into
      profile, rail-ordering and onboarding extensions,
      `HardwareVitalsDrawerView` into tab and sheet-grammar files, and
      `PluginMarketplaceView` into its four sheets.

## Phase 4 (`v0.10.x`) — Trust, Integrity & Core Bug Closure

Shipped as incremental `0.10.x` patch releases (no major user-visible surface churn):

- [x] **4.1 Pre-consent plugin/theme loading & backup allowlist** — completed:
      added static `manifest.json` pre-consent before `swift build` or `dlopen`
      (`ExternalPluginWorkflowCoordinator`, `PluginJITCompiler`,
      `PluginDynamicLoader`, `ThemeManager`, `PluginMarketplaceView`), immutable
      SHA-256 `0444` dylib staging in `PluginDynamicLoader`, and fail-closed
      explicit preference allowlist in `PurahConfigBackupManager`.
- [x] **4.2 `PurahSMCHelper` hardening (Apple Silicon)** — completed: extracted
      shared `PurahSMCProtocol` target, upgraded XPC peer auth to
      `audit_token_t` + SHA-256 (fail-closed in Release), added 5s XPC reply
      timeouts and explicit malformed-request error replies, added fan
      manual-mode rollback on `F*Tg` failure, fail-safe thermal fuse on
      unreadable sensors, honest `CHWA` 80%-only reporting, and CI unit tests.
- [x] **4.3 Broken ecosystem flows** — completed: removed duplicate
      `@_cdecl("purahSetHostActionBridge")` in `PurahPluginScaffoldGenerator`
      with real `swift build` CI compile test, fixed `xcrun` fallback, and wired
      remote Market plugin download + `SHA-256` verification + consent install.
- [x] **4.4 High-ROI daily-driver fixes** — completed: localized all 128
      hardcoded Simplified Chinese strings & Light Mode tokens in
      `OnboardingWorkbenchView` (plus `OnboardingGuideStep` and Todo due-date
      menus, with a zero-CJK CI guard); wired EventKit write-back for Todo
      rename/due-date/delete/handoff and enabled `.composite` mode; added UUID
      filenames and safe inline local image rendering in Notes; added cold-start
      handoff queueing in `TerminalManager`; added opt-in Clipboard
      password-manager exclusion & pause toggle; updated `release.sh` and docs
      to Apple Silicon only + accurate binary/signing/Homebrew 5 guidance.

## Phase 5 (`v0.10.x`) — Native Desktop Polish & Engineering Hardening

Shipped as incremental `0.10.x` patch releases:

- [x] **5.1 Full-screen Spaces, display identity & edge hygiene** — completed:
      added configurable `showInFullScreenSpaces` (`.fullScreenAuxiliary`)
      across rails, Sculptor dock, HUD, context menus, and hover previews with
      Space/wake observers; replaced hardcoded `screens[1]` with
      `DisplaySelector` (`CGDisplayIsBuiltin` + `CGDirectDisplayID`); bounded
      edge triggers to `visibleFrame` + raw-motion seam checks; unified
      `ignoresMouseEvents` via `RailSpatialEngine.containsInteractivePoint`;
      restricted `Escape` dismissal to key Purah panels and guarded frozen URL
      commands.
- [x] **5.2 Background energy & main-thread offloading** — completed: offloaded
      `HardwareVitalsService` 1Hz IOKit/SMC/CoreWLAN probes onto non-main actor
      `VitalsHardwareProbeWorker`; paused idle `SystemMusicSyncService` 2s
      heartbeat when no player runs; capped `ScriptRunwayDrawerView`
      `TimelineView` to 30Hz; fixed `DiagnosticLogger` formatter race, version
      header, and `runway.lastOutput` redaction; upgraded CI
      `PerformanceBudgetTests` with live-service idle energy gate (+0.10% CPU,
      0.05ms median MainActor hop) and tightened `MemoryFootprintTests`.
- [x] **5.3 Codebase maintainability & parallel CI** — completed: decomposed
      `PurahWorkspaceStore.swift` from 4,617 LOC to 391 LOC (-91.5%) across
      focused `@Observable` sub-stores (`PurahAlertStore`,
      `PurahOnboardingStore`, `PurahMediaDisplayStore`, `PurahDrawerStateStore`)
      and modular extensions; eliminated all 156 unisolated test store/l10n
      calls with a zero-exemption CI guardrail; removed redundant
      `-strict-concurrency=complete`, fixed CI `Package.resolved` cache key, and
      documented/excluded unused iOS sources in `Packages/SwiftTerm`.
- [x] **5.4 Complete local backup archive & signed manifests** — completed:
      fixed unreachable partial corrupt-pod quarantine branch; added portable
      `.purahbackup` ZIP archive with SHA-256 manifest, symlink/traversal/zip-
      bomb protection, optional file-backed Notes/Shelf/Clipboard/Scripts, and
      clean-slate restore; added CryptoKit Ed25519 `ManifestSignatureVerifier`
      for `release-info.json` and `Purah-Market/catalog.json`; added async-
      signal-safe UTC timestamps & rotation to `CrashReporter`, surfaced
      `crash-log.txt` + Clear / Reveal `.ips` / Report on GitHub in
      `DiagnosticReportView`, and made `LaunchHealthMarker` alerts open
      Diagnostics.

## Phase 6 (`v0.11`) — Personal Assistant & Daily-Driver Depth

Three parallel product tracks elevating daily retention:

- [x] **6.1 Personal Assistant AI + open Plugin↔AI Capability Bridge** —
      completed: built `PurahPluginAIBridge` across built-in pods, C-ABI
      `.dylib` (`purahGetAIContext`/`purahGetAIActions`/`purahExecuteAIAction`),
      and JS plugins (`getAIContext`/`getAIActions`/`executeAIAction` +
      `purah.askAI`); added Apple Intelligence multi-turn memory, named HTTP
      provider profiles (with custom base URL, `maxTokens`, `thinking_delta`),
      CLI session provenance + `--model` forwarding, and multi-action approval
      cards.
- [x] **6.2 Folder-backed Notes & writable Calendar/Todos** — completed: added
      non-destructive external Markdown folder mounting & watching in Quick
      Notes (preserving unmanaged files, CJK-aware word count, 48-char
      auto-title); exposed in-drawer Calendar event create/edit/delete &
      per-calendar visibility filters; added Todo in-drawer search, custom due
      date picker, and Reminders list picker.
- [x] **6.3 Scripts, Terminal, Handoff & Music resilience** — completed: added
      cached login-shell `PATH`, per-script `cwd`, concurrent execution, and
      scrollable run history in `ScriptRunwayService`; added `⌘F`/`⌘T`/`⌘W`/
      `⌘1-5`, OSC 7 live tab titles, 5,000-line scrollback, and Bash/Fish
      integration with exit-code alerts in Terminal; completed the 10-pod
      Cross-Pod Handoff graph with rail drag-over intent badges; added a
      Perl-free Apple Music + Spotify fallback tier and dynamic per-player
      launcher in Music.

## Phase 7 (`v0.11.x`) — Dual-Track Plugin Ecosystem

- [x] **7.1 Track 1 JS as the zero-compile 90% runtime** — completed: moved JS
      execution off `@MainActor` onto a dedicated background queue; added
      manifest-declared, consent-gated capabilities (`PurahJSCapabilityPolicy`
      domain-allowlisted `purah.http.fetch`, scheme-allowlisted `openURL`,
      `setAlert`/`clearAlert`, `contextMenu`, `SecretStore`-backed
      `secretField`); added 7 rich `PurahDeclarativeNode` primitives
      (`textField`, `toggle`, `slider`, `picker`, `image`, `markdown`, `link`);
      added `.purahplugin` archive support, JS dev hot-reload watcher, 5
      curated Track 1 JS starter plugins (`Examples/PurahMarketStarterPlugins`),
      and `scripts/validate_market_catalog.py`.
- [x] **7.2 Track 2 Swift SDK & out-of-process isolation** — completed:
      published versioned zero-dependency SwiftPM SDK (`Packages/PurahPluginSDK`
      exporting `PurahPluginSDK` & `PurahThemeSDK`) + `Examples/PurahExampleThemePlugin`
      and multi-track scaffold templates (JS, Swift, JSON/Swift Themes); closed
      Track 2 bridge gaps (`requestCapability`, `playSound`, `togglePin`,
      `dismiss`); shipped out-of-process `PurahPluginHost` +
      `PurahPluginHostProtocol` + crash-isolating `OutOfProcessPluginHostClient`
      (requiring no Developer ID); added per-plugin `PluginDiagnosticConsole` &
      `PluginConsoleView` in Settings.

## Phase 8 (`v0.12`) — Personal Assistant Kernel

- [x] **8.1 Graded ambient window perception and role and provider policies** —
      completed. `AmbientPerceptionService` reads L1 active-window metadata
      (`NSWorkspace`, Accessibility title, browser URL, and selected text) and
      runs opt-in L2 window capture (`ScreenCaptureKit` and `Vision` OCR).
      `PermissionManager` tracks `accessibility` and `screenRecording` grants.
      `AIRoleCapabilityPolicy` separates `assistant`, `interpreter`, and
      `transform` role tiers, and `AIProviderCapabilities` resolves Vision, MCP,
      native tools, background memory extraction, and local execution flags per
      provider.
- [x] **8.2 Native MCP client and multi-round HTTP tool loop** — completed.
      `PurahMCPClient` connects to `stdio` and Streamable HTTP MCP servers over
      JSON-RPC 2.0 for tool discovery and execution. `AIToolOrchestrator` merges
      read-only `PurahPluginAIBridge` tools with discovered MCP tools and runs a
      bounded multi-round tool loop across OpenAI, Ollama, and Anthropic HTTP
      providers while keeping mutating workspace actions on explicit approval
      cards. `LocalSkillMatcher` ranks context-relevant skills above the
      composer, and `AIAssistantRoleWorkbenchView` renders collapsible
      `AIToolInvocationStep` traces via `PurahScrollableBody`.
- [x] **8.3 Three-layer session storage and SQLite FTS5 personal memory** —
      completed. `AISessionTranscriptStore` moves per-session `[AIChatMessage]`
      payloads out of `UserDefaults` into atomic JSON transcript files, applies
      retention against `updatedAt`, maintains `rollingSummary` for long
      threads, and distills uncaptured turns before pruning expired sessions.
      `PersonalMemoryStore` backs durable user facts with SQLite WAL and FTS5
      BM25 recall, supersede chains, and `MemoryTurnReceipt` 1-click undo
      (`revert`). `MemoryConsolidator` extracts facts after assistant turns
      without spawning CLI subprocesses, and AI Settings includes a searchable
      Personal Memory Manager.

## Phase 9 (`v0.12.x`) — Agent Harness, Input-First Timeline & Namespaced Memory

- [x] **9.1 Two-stage `--help` CLI capability probe, unified HTTP profiles, and three-slot `AIModelRouter`** —
      completed. `CLITemplateProbe.probeCapabilities` inspects `<binary> --help`
      and `<binary> <subcommand> --help` to build a `CLIDiscoveredContract` for
      stream protocols, session flags, model flags, file flags, and MCP config
      flags. Named HTTP profiles accept keyless loopback endpoints (`localhost`,
      `127.0.0.1`, `[::1]`, and `.local`). `AIModelRouter` routes
      `mainAssistant`, `fastWorkflow`, and `backgroundMemory` slots across
      providers with automatic fallback. HTTP image requests send optimistic
      vision payloads first and retry with local `Vision` OCR text on HTTP 400
      or 422 errors.
- [x] **9.2 Input-first single continuous timeline, invisible chapters, and stateless workflows** —
      completed. `AIAssistantThreadView` replaces multi-tab role switching with
      one continuous timeline and removes the top mode strip and duplicate
      header settings button. `AIChapterBoundaryReason` resets inference context
      after a two-hour idle gap, on a new calendar day, or on **New Topic**
      while keeping prior messages visible in the scrollback.
      `RoleIntentSuggester` scores draft text and offers contextual role pills
      above the composer for stateless transform turns.
      `AISearchAndSavedOverlayView` searches full transcripts and starred
      replies, and AI Settings collapses **Local Skills** into a single summary
      row with on-demand search.
- [x] **9.3 Memory namespaces, CoALA tri-partite memory types, and CLI batch consolidation** —
      completed. `PersonalMemoryStore` migrates Phase 8 SQLite tables in place,
      partitions entries by `PersonalMemoryNamespace` (`global`, `app:<bundle>`,
      and `role:<id>`), and classifies entries with `PersonalMemoryType`
      (`procedural`, `semantic`, and `episodic`). `AIMemoryReadScope` and
      `AIMemoryWritePolicy` enforce per-role read and write boundaries.
      `MemoryConsolidator` batches uncaptured chapter turns into a single
      background CLI extraction guarded by `CancellableCLIProcessBox` when no
      HTTP or on-device extractor is configured.
- [x] **9.4 Prompt cache prefix stability and old-turn tool clearing** —
      completed. `AIActionDraftParser.staticInstructions` and
      `PersonalMemoryStore.staticCoreProfileBlock` keep the system prompt prefix
      byte-identical across turns and move live workspace state, ambient window
      context, and BM25 recall into the final user turn trailer. Anthropic HTTP
      requests mark system and tool prefixes with `ephemeral` `cache_control`
      breakpoints. `AIContextBudget.clearingStaleToolOutputs` replaces old
      multi-round tool outputs outside the recent retention window with compact
      placeholders before fitting the token budget.

---

## Explicitly not doing

Named here so they stop resurfacing:

- Intel Macs — Apple Silicon only
- Apple Developer ID ($99/yr) & Notarization — pinned self-signed cert (`SigningIdentity.lock`) + self-hosted Homebrew tap (`rheatin/tap/purah`) is the permanent distribution trade
- Simultaneous multi-display rails — a user has one cursor, so a single active-screen rail following the pointer is intentional
- iOS, iPadOS or Windows companions
- Global keyboard command palette — Purah is intentionally mouse-first and zero-keyboard; cross-pod handoff, rail drops, and status menu quick-switchers keep every action pointer-driven
- Cloud sync — covered locally by the `.purahbackup` portable archive
- Heavy on-disk clipboard encryption — personal local history; privacy is handled via opt-in exclusion rules rather than disk crypto
- Coding-IDE workspace agent in AI Pod — AI stays a personal assistant, open to all built-in and third-party plugins via a shared capability bridge
