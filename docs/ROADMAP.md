# Purah Road Map

The order below is not "what would be fun to build". It is the order in which
things stop a stranger from using Purah, then stop them from trusting it, then
stop them from keeping it.

Last reviewed: 2026-12-16 (v0.10.9)

---

## Where the product stands

| Area | State |
|---|---|
| Features | 10 built-in plugins (`Vitals` + `PurahSMCHelper` SMC battery/fan controls, `Notes` with editable Markdown tables, `Music`, `Shelf`, `Scripts`, `Calendar`, `Todos`, `Terminal`, `Clipboard`, `AI`), 4 built-in themes (`Liquid Native`, `Sheikah Slate`, `Daylight Paper`, `Tactile Studio`), 3-zone Sculptor snapping & per-pod drawer widths, Cross-Pod Handoff, themed context menus, mouse-first Profile & Theme quick-switchers, `purah://` URL scheme, and native macOS `AppIntents` |
| Quality | 1,677 tests across 178 suites, Swift 6 strict concurrency with warnings-as-errors, source-level guards for tooltips, header anatomy, inward drawer dropdowns, and motion tokens, 2x Retina theme visual acceptance tests, and an isolated CI `phys_footprint` + idle CPU budget gate. Next focus: removing 156 unisolated test calls (`--no-parallel`), testing `PurahSMCProtocol` in CI, and offloading `HardwareVitalsService` probes from `@MainActor` |
| Distribution | Apple Silicon only. Pinned self-signed certificate (`SigningIdentity.lock`), distributed via self-hosted Homebrew tap (`rheatin/tap/purah`). Grants survive updates and `brew` installs cleanly; `release-info.json` publishes `signingCertFingerprint` to detect certificate changes before download. Long-term no Apple Developer ID ($99/yr) |
| Ecosystem | C-ABI `1` (`1...1`) Swift & JS plugin SDKs (`Examples/PurahExamplePlugin`, `Examples/PurahExampleJSPlugin`, `PurahExternalThemeSDK.swift`) with additive `handoff.receive` / `handoff.send` support plus bilingual developer guides. `PluginCatalogService.catalogURL` is live at [`rheatin/Purah-Market`](https://github.com/rheatin/Purah-Market) (`catalog.json`, hosting **Obsidian Mono**). Known v0.10.9 gaps queued in `v0.10.x`: wiring remote Market plugin downloads and fixing duplicate `@_cdecl` in `PurahPluginScaffoldGenerator` |
| Trust | Permission matrix, risk classification, checksums, Track 2 Theme SHA-256 staging, AI workspace traversal & backup secret redaction, and `SecurityConfirmationSheet`. Known v0.10.9 gaps queued in `v0.10.x`: static `manifest.json` pre-consent before `swift build`/`dlopen`, SHA-256 staging for Pod `.dylib`s, Track 2 Theme/Rebuild consent, backup allowlist, and `audit_token_t` auth in `PurahSMCHelper` |
| Localization | `en`, `zh-Hans`, and `zh-Hant` (1,303 keys each) locked in sync by `LocalizationTests`. Known v0.10.9 gap queued in `v0.10.x`: localizing 128 hardcoded Chinese strings in `OnboardingWorkbenchView` |
| Resources | ~33–46 MB physical footprint idle (`phys_footprint`), ~1.1–1.2% idle CPU. Music visualizer uses pure Core Animation + ProMotion `CADisplayLink` with power-gated audio tap; O(1) revision-keyed `PurahSurfaceTokens` & layout caching. Next focus (`v0.10.x`): moving 1Hz Vitals IOKit/SMC/CoreWLAN probes off `@MainActor` and pausing Music heartbeat when idle |
| Diagnostics | An async-signal-safe local crash reporter (`crash-log.txt`, never uploaded), launch-health and update-install markers, and an exportable diagnostic log. No telemetry and no remote reporting |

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

- [ ] **4.1 Pre-consent plugin/theme loading & backup allowlist** — require a
      static `manifest.json` before running `swift build` or `dlopen` so
      `SecurityConfirmationSheet` gates native Pod loading, Track 2 Theme
      imports, and permission-escalating rebuilds; apply immutable SHA-256
      `0444` dylib staging to `PluginDynamicLoader` (matching
      `ThemeDynamicLoader`); convert `PurahConfigBackupManager` from blocklist
      to an explicit non-executable allowlist.
- [ ] **4.2 `PurahSMCHelper` hardening (Apple Silicon)** — extract a shared
      `PurahSMCProtocol` target linked by both `PurahCore` and
      `PurahSMCHelper`; switch XPC peer verification from `kSecGuestAttributePid`
      to `audit_token_t` + SHA-256 (fail-closed in Release); add XPC reply
      timeouts, fan manual-mode rollback on `F*Tg` write failure, fail-safe
      thermal fuse when sensors go unreadable, and honest `CHWA` 80%-only
      capability reporting.
- [ ] **4.3 Broken ecosystem flows** — fix duplicate
      `@_cdecl("purahSetHostActionBridge")` in `PurahPluginScaffoldGenerator`
      (plus a CI compile test); wire `PluginMarketplaceView` remote plugin
      **Install** to actually download, verify `SHA-256`, review, and install
      from `manifest.downloadUrl`.
- [ ] **4.4 High-ROI daily-driver fixes** — localize all 128 hardcoded
      Simplified Chinese strings and Light Mode ink in
      `OnboardingWorkbenchView`; wire EventKit write-back for Todo
      rename/due-date/delete/handoff and restore `.composite` in
      `TodoPlugin.supportedDrawerModes`; render pasted `![Image](...)` inline
      in Notes with UUID filenames; queue cold-start `TerminalPlugin` handoffs
      until the terminal view mounts; add an opt-in Clipboard exclusion toggle
      (`TransientType` + password managers, without blocking normal macOS
      copy/paste); update `release.sh` release-note copy to **Apple Silicon
      only** and fix stale `README`/`OWNER_ACTIONS` commands.

## Phase 5 (`v0.10.x`) — Native Desktop Polish & Engineering Hardening

Shipped as incremental `0.10.x` patch releases:

- [ ] **5.1 Full-screen Spaces, display identity & edge hygiene** — add
      configurable `.fullScreenAuxiliary` across rails, Sculptor dock, HUD,
      context menus, and hover previews (plus Space-change / wake observers);
      replace hardcoded `screens[1]` with `CGDisplayIsBuiltin` + stable
      `CGDirectDisplayID` (keeping single active screen); strictly bound edge
      triggers inside `visibleFrame` to avoid Left/Right Dock & Stage Manager
      collisions; unify `ignoresMouseEvents` ownership; restrict `Escape`
      dismissal to when a Purah panel is key.
- [ ] **5.2 Background energy & main-thread offloading** — move
      `HardwareVitalsService` 1Hz IOKit/SMC/CoreWLAN probes off `@MainActor`
      onto a dedicated background worker publishing immutable snapshots; pause
      `SystemMusicSyncService.statusHeartbeatTimer` when no media player is
      running; cap `ScriptRunwayDrawerView` `TimelineView` to 30Hz; upgrade CI
      `PerformanceBudgetTests` to measure live background services and enforce
      real unmount memory drop.
- [ ] **5.3 Codebase maintainability & parallel CI** — decompose the 5.9k-LOC
      `PurahWorkspaceStore` into focused `@Observable` sub-stores
      (`RailLayoutStore`, `OnboardingStore`, `AlertStore`, `MediaPodStore`,
      `ProfileStore`); replace 156 unisolated test calls with `TestDefaults` to
      re-enable parallel `swift test`; add CI unit tests for `PurahSMCProtocol`
      and mock-screen multi-display geometry; fix hardcoded `/Users/char/...`
      path in `PluginArchitectureTests`; clean up `.unsafeFlags` on exported
      libraries and document/trim vendored `Packages/SwiftTerm`; migrate static
      localization dictionaries to `.xcstrings` / JSON bundles.
- [ ] **5.4 Complete local backup archive & signed manifests** — upgrade
      Configuration Backup into an optional `.purahbackup` archive carrying
      file-backed Notes, Shelf, Scripts, and Clipboard favorites with
      clean-slate restore semantics (and fix the unreachable corrupt-pod
      quarantine branch); add Ed25519 signature verification to
      `release-info.json` and `Purah-Market/catalog.json`; gate
      `SigningIdentity.lock` cleanly for OSS contributors while protecting
      release builds; surface `crash-log.txt` directly in
      `DiagnosticReportView`.

## Phase 6 (`v0.11`) — Personal Assistant & Daily-Driver Depth

Three parallel product tracks elevating daily retention:

- [ ] **6.1 Personal Assistant AI + open Plugin↔AI Capability Bridge** — keep
      AI focused on being a fast personal assistant (not a coding-IDE
      workspace): add multi-turn memory to Apple Intelligence, multiple named
      HTTP provider profiles, and a unified **host Plugin↔AI bridge** so every
      built-in *and* third-party (JS/Swift) Pod Plugin can declare readable
      context snippets and approval-gated assistant actions — plus call
      `askAI` from plugins.
- [ ] **6.2 Folder-backed Notes & writable Calendar/Todos** — allow Quick Notes
      to mount any local Markdown folder (Obsidian vault, iCloud Drive, local
      docs) with safe two-way file watching, inline images, and CJK word count;
      expose Calendar in-drawer event create/edit (wired to existing
      `SystemCalendarSyncService.createEvent`) and per-calendar visibility
      filters; finish full Todos EventKit CRUD and custom due-date/list
      pickers.
- [ ] **6.3 Scripts, Terminal, Handoff & Music resilience** — run
      `ScriptRunwayService` with cached login-shell `PATH`, per-script `cwd`,
      concurrent runs, and full scrollable log history; add `⌘F`/`⌘T`/`⌘W`,
      dynamic per-tab titles, and Bash/Fish integration to Terminal; complete
      the 10-pod Cross-Pod Handoff graph (including AI/Scripts/Calendar/Vitals/
      Clipboard) with lightweight rail drag-over intent badges; prepare a
      graceful AppleScript/JXA/Spotify fallback for Music that does not depend
      on `/usr/bin/perl` `DynaLoader`.

## Phase 7 (`v0.11.x`) — Dual-Track Plugin Ecosystem

- [ ] **7.1 Track 1 JS as the zero-compile 90% runtime** — move JS execution
      onto a dedicated background queue; add manifest-declared, consent-gated
      async capabilities (domain-allowlisted `purah.http.fetch`, `openURL`,
      `askAI`, `setAlert`, `contextMenu`, Keychain-backed `secretField`);
      expand `PurahDeclarativeNode` with `textField`, `toggle`, `slider`,
      `picker`, `image`, `markdown`, and `link`; ship `.purahplugin` archive
      packaging, `FSEvents` auto-reload, and 5–8 official curated JS plugins +
      bundled themes in `Purah-Market` with automated PR CI validation.
- [ ] **7.2 Track 2 Swift SDK & out-of-process isolation** — publish a tiny
      versioned SwiftPM SDK package (replacing copy-pasted 2,836-line SDK
      files); introduce an XPC out-of-process plugin host for native Track 2
      plugins so plugin crashes cannot bring down the edge rail and untrusted
      dylibs cannot inherit Purah's `SecCode` access to `PurahSMCHelper` or
      TCC; add a per-plugin Console/JSON-error inspector in Settings.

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
