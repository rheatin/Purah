# Project Purah — Agent Guidelines

Purah is a macOS ambient edge-rail workspace (`LSUIElement = true`) built as a single Swift 6 package (`PurahSMC`, `PurahCore`, `PurahUI`, `PurahApp`). Domain vocabulary lives in `GLOSSARY.md`.

## Irreducible Domain Invariants
- **Zero-Block Click-Through**: `AmbientRailWindow` stays click-through (`ignoresMouseEvents = true`, `hitTest -> nil`) everywhere outside active/pinned drawer cards, pinned preview sidecars, and open `InDrawerDropdown` panels. Never steal key-window focus on hover.
- **Physical Co-Planar Bezel Slide**: Drawers slide solidly from the screen edge (`.move(edge:)`, never opacity fades) and match their rail bar height (`drawerHeight == barHeight`). Mount stepped drawer cards lazily (`if isExpanded`).
- **Host-Owned Chrome & Single Control Point**: The host owns 8pt rail bars (`PurahRailBarDescriptor`), stepped chip cards (`makeSteppedDrawerContent`), drawer header tools (`PurahDrawerHeaderTools` / `headerTrailingItems` / `onHeaderAction`), and Layer 1 plugin settings. Cross-pod controls live on concern pages; pod pages link read-only.
- **Default Composite Principle**: Built-in pods start composite (`isDecomposed == false`); stepped decomposition is opt-in user state.
- **Theme & Motion Discipline**: Route all colors, fills, radii, borders, and fonts through `PurahSurfaceTokens` / `ThemeManager`, and repeated curves through `PurahMotionPolicy`. Never branch on theme IDs or use system materials/system `ColorPicker`.
- **Localization & Accessibility**: Keep `en`, `zh-Hans`, and `zh-Hant` 100% synced (`LocalizationTests` pins exact `zh-Hant` key count). Every `Toggle("")` / `Slider(...)` requires an accessibility label; every icon-only `Button` requires `.help(...)`.
- **Non-Regression & Ambiguity**: Never degrade click-through, co-planar height, or persistence; ask the user when product intent or trade-offs are genuinely ambiguous.
- **Pinned Code-Signing Identity**: Every release and in-place update must be signed by the certificate in `SigningIdentity.lock`. macOS binds TCC grants (Calendar, Reminders, Microphone) to the designated requirement; an ad-hoc signature falls back to the cdhash and re-prompts on every update. `build.sh` / `release.sh` refuse any other identity, and `UpdateInstallScript` refuses to swap in a bundle with a different leaf certificate. Changing the pin is a deliberate fleet-wide migration (`PURAH_ALLOW_IDENTITY_CHANGE=1`), never a convenience flag.

## Build, Test & Isolation
- **Never Touch Real User Stores in Tests**: Inject isolated `TestDefaults` / `ScopedPluginStorage(pluginId:..., defaults:)` / temp directories; never write to `UserDefaults.standard` or `~/Library/Application Support/Purah`.
- Swift 6.0+ strict concurrency (`-warnings-as-errors` on product targets); Swift Testing (`@Suite`, `@Test`, `#expect`).
- Commands: `swift build --disable-sandbox`, `swift test --disable-sandbox --filter <Suite>`.
- Commit prefixes: `✨Feat:[Scope]`, `🐛Fix:[Scope]`, `⚡️Perf:[Scope]`, `🧪Test:[Scope]`, `💄UI:[Scope]`.
