---
status: accepted
---

# Declarative Theme Packs and Unified Market Catalog

We chose declarative, non-executable **Theme Packs** (single-file versioned `.purahtheme` JSON) over executable C-ABI theme plugins so users can safely import, share, and hot-swap radically different visual styles across Rails, Drawers, Settings, and Terminal without compiler toolchains, ABI lock-in, or code-execution security audits.

## Considered Options

- **Executable C-ABI / SwiftUI Theme Plugins**: Rejected for v1 because it couples external skins to host binary/SwiftUI internals, requires JIT compilation and security review like **Pod Plugins**, and breaks easily across releases.
- **Hardcoded Multi-Theme Enum (`AppThemeStyle`)**: Rejected because adding or tweaking themes requires rebuilding the app and cannot support community or AI-generated themes.
- **Declarative `.purahtheme` JSON + Host Material/Effect Presets (Accepted)**: Pure data defines dual-polarity (`dark`/`light`) surface ladders, borders, concentric corners, typography families, motion/glow character, **Pod Accent Policy** (`perPod` or `monochrome`), semantic alarm colors, and Terminal ANSI 16 palettes, referencing host-owned native SwiftUI/Metal material presets by name.

## Consequences

- **Market catalog compatibility**: Remote `catalog.json` adds a sibling top-level `"themes"` array alongside `"plugins"` (retaining `schemaVersion: 1`), so older Purah clients safely ignore `"themes"` and plugin-only catalogs decode with `themes = []`. Built-in Theme Pack IDs (`liquid-native`, `sheikah-slate`, `daylight-paper`, `tactile-studio`) cannot be shadowed by remote entries.
- **Host-owned layout invariants**: Themes cannot alter physical rail geometry, 2D hit-testing boxes (`AmbientRailWindow`), or interaction timing, guaranteeing zero regression to Purah's click-through and ergonomic guarantees.
- **Internal token convergence (completed)**: All built-in drawers and Settings views now resolve surfaces, corners, borders, and typography through the O(1) revision-keyed `PurahSurfaceTokens` contract.

## Amendment — Dual-Track Theme Microkernel & Live Purah-Market

- **Track 1 (Default)**: Declarative `.purahtheme` JSON and asset bundles remain the zero-code fast path.
- **Track 2 (Opt-in C-ABI Surface Renderers)**: Themes that require procedural surface overlays (such as built-in `purah.sheikah-runes` or third-party Swift Theme Packages) may bind a capability-declared C-ABI renderer (`PurahExternalThemeSDK.swift`). External dylibs are staged by SHA-256 (`copy → hash → move`) prior to `dlopen`, and renderer views are strictly click-through (`hitTest == nil`).
- **Live Registry**: `PluginCatalogService.catalogURL` now targets [`rheatin/Purah-Market`](https://github.com/rheatin/Purah-Market) (`catalog.json`) with `ReleaseMirror` failover and `SHA-256` verification, hosting `obsidian-mono` as the official example theme.
