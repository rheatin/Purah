# Purah Road Map

The order below is not "what would be fun to build". It is the order in which
things stop a stranger from using Purah, then stop them from trusting it, then
stop them from keeping it.

Last reviewed: 2026-12-09 (v0.10.3)

---

## Where the product stands

| Area | State |
|---|---|
| Features | 10 built-in plugins (`Vitals`, `Notes`, `Music`, `Shelf`, `Scripts`, `Calendar`, `Todos`, `Terminal`, `Clipboard`, `AI`), 4 built-in themes (`Liquid Native`, `Sheikah Slate`, `Daylight Paper`, `Tactile Studio`), Cross-Pod Handoff ("Send to…" right-click submenus + edge rail-bar drops across built-in and external plugins), themed context menus with submenus and keyboard navigation, mouse-first Profile & Theme quick-switchers, per-CLI AI harness settings, `purah://` URL scheme, and native macOS `AppIntents` |
| Quality | 1,590+ tests across 172 suites, Swift 6 strict concurrency with warnings-as-errors, source-level guards for tooltips, header anatomy, inward drawer dropdowns, and motion tokens, 2x Retina theme visual acceptance tests, and an isolated CI `phys_footprint` + idle CPU budget gate. The ratchets are now at zero: no built-in plugin view hardcodes a corner radius, and no test suite writes the shared `UserDefaults` |
| Distribution | Pinned self-signed certificate (`SigningIdentity.lock`), on a self-hosted Homebrew tap (`rheatin/tap/purah`). Grants survive updates and `brew` installs cleanly; `release-info.json` now publishes `signingCertFingerprint`, so the updater catches a certificate migration before downloading instead of quitting into a failed install. **A DMG download from the website still hits Gatekeeper** |
| Ecosystem | Clean ABI `1` (`1...1`) zero-dependency C-ABI Swift & JS plugin SDKs (`Examples/PurahExamplePlugin`, `Examples/PurahExampleJSPlugin`, `PurahExternalThemeSDK.swift`) with additive `handoff.receive` / `handoff.send` support plus bilingual developer guides. `PluginCatalogService.catalogURL` is live at [`rheatin/Purah-Market`](https://github.com/rheatin/Purah-Market) (`catalog.json`, with `ReleaseMirror` failover and `SHA-256` verification), hosting **Obsidian Mono** as the official example theme. Third-party plugins install from local Swift packages, prebuilt `.dylib`s, Git URLs, or one-click scaffold templates |
| Trust | Permission matrix, risk classification, checksums, SHA-256 dylib staging before `dlopen`, AI workspace traversal & backup secret redaction, and per-permission install-time review (`SecurityConfirmationSheet`) for all sideloaded packages, `.dylib`s, and Git installs |
| Localization | `en`, `zh-Hans`, and `zh-Hant` are 100% complete (including context menus and onboarding presets) and locked in sync by `LocalizationTests`; incomplete partial locales have been removed |
| Resources | ~33–46 MB physical footprint idle (`phys_footprint`), ~1.1–1.2% idle CPU. Phase 1 & Phase 2 runtime optimizations eliminated `TimelineView` from the Music visualizer (now pure Core Animation + ProMotion `CADisplayLink` with power-gated audio tap), added O(1) revision-keyed `PurahSurfaceTokens` caching, isolated 1Hz Vitals/Music observation from rail/window shells, added revision-keyed layout caching, and gated CI on `MemoryFootprintTests` + `PerformanceBudgetTests` |
| Diagnostics | An async-signal-safe local crash reporter (`crash-log.txt`, never uploaded), launch-health and update-install markers, and an exportable diagnostic log. No telemetry and no remote reporting |

---

## Phase 0 — Blockers. Ship nothing public until these are done

- [x] **0.1 Distribution without Gatekeeper** — decided 2026-10-30: a
      self-hosted Homebrew tap instead of the $99 Developer ID, and it is live:
      `brew install --cask rheatin/tap/purah`. The official `homebrew/cask` tap
      quarantines downloads and drops casks that fail Gatekeeper, so it cannot
      carry an unnotarized app; a personal tap can. `release.sh` writes
      `dist/purah.rb` on every release and the generated cask is verified to
      download and checksum-match. Notarization is deferred, not cancelled — it
      is the only way to stop the wall for people who download the DMG
      directly, and it stays a Phase 0 item. See
      [`OWNER_ACTIONS.md`](OWNER_ACTIONS.md).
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

---

## Explicitly not doing

Named here so they stop resurfacing:

- iOS, iPadOS or Windows companions
- Global keyboard command palette — Purah is intentionally mouse-first and zero-keyboard; cross-pod handoff, rail drops, and status menu quick-switchers keep every action pointer-driven
- Cloud sync — the JSON export/import in Configuration Backup covers it
- A plugin sandbox: the cost outweighs the benefit. Permission declaration plus
  install-time consent is the trade this product can afford.
