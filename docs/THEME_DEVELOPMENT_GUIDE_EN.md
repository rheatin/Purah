# Project Purah — Authoritative Theme Development Guide

Welcome to theme development for **Project Purah (macOS Magnetic Edge Rails & Ambient Ergonomic Kernel)**!

Purah is built on a **Microkernel Dual-Track Theme Architecture**: host UI primitives are completely style-agnostic and contain zero hardcoded theme-name branches. Both human designers and zero-context autonomous AI coding agents can craft arbitrarily expressive themes — from pure declarative material packs to fully programmable SwiftUI `Canvas` / CoreGraphics surface renderers — **without modifying a single line of Purah Base**.

---

## 0. Zero-Context AI Agent Quick-Bootstrap Contract

If you are an autonomous coding agent operating in a standalone workspace **with no access to Purah's host source tree**, follow this contract together with the single-file SDK `PurahExternalThemeSDK.swift` to deliver a 100% compliant theme on the first attempt:

### Step 1 — Choose Your Track

| Aesthetic Goal | Recommended Track | Deliverable | Compilation Needed |
| :--- | :--- | :--- | :---: |
| Custom palettes, geometry radii, typography + bundled fonts, backdrop optics, procedural or custom tileable textures, multi-layer outer/inner shadows, multi-pass strokes (gradients & dashes), press kinematics, rail bar finishes | **Track 1: Orthogonal Declarative Theme Pack** | Single `*.purahtheme` JSON file, or a `*.purahtheme/` directory bundle (`theme.json` + `textures/` + `fonts/`) | No |
| Everything in Track 1 **plus** arbitrary procedural vector art, custom path outlines, dynamic corner ornaments, or full custom painting for selected surface slots | **Track 2: Programmable Swift Theme Package** | Standalone Swift Package (`Package.swift` + `PurahExternalThemeSDK.swift` + renderer source); Purah JIT-compiles & packages it into `*.purahtheme/` (with `renderer.dylib`) | Yes (automatic host JIT build) |

### Step 2 — Locate & Copy `PurahExternalThemeSDK.swift` Verbatim (Track 2 Only)

Locate the official zero-dependency single-file SDK in this order:
1. **Standard Installed App Path (Preferred)**:
   `/Applications/Purah.app/Contents/Resources/ThemeSDK/PurahExternalThemeSDK.swift`
2. **Fallback via Spotlight Bundle ID Lookup**:
   ```bash
   APP_PATH=$(mdfind "kMDItemCFBundleIdentifier == 'com.rheatin.purah'" | head -n 1)
   cp -p "$APP_PATH/Contents/Resources/ThemeSDK/PurahExternalThemeSDK.swift" Sources/<YourThemeTarget>/
   ```
3. **Inside the Purah Source Repository**:
   `Sources/PurahUI/Resources/PurahExternalThemeSDK.swift`

> **Mandatory Rule**: Copy `PurahExternalThemeSDK.swift` **unchanged** into your target's source folder. Never strip, edit, or hand-redeclare any SDK types, enums, or C-ABI bridge helpers.

### Step 3 — Installation, Import & Official `Purah-Market` Entry Points

Users and developers can discover or install themes directly from **Purah Settings → Market → Themes**:
- **Official Marketplace (`Purah-Market`)**: Purah fetches [`rheatin/Purah-Market`](https://github.com/rheatin/Purah-Market)'s `catalog.json` (`https://raw.githubusercontent.com/rheatin/Purah-Market/main/catalog.json`, with automatic `ReleaseMirror` failover) and verifies optional `sha256` digests before importing downloaded `.purahtheme` files. **Obsidian Mono** (`themes/obsidian-mono.purahtheme`) is hosted there as the official Track 1 example theme.
- **Single JSON file**: `MyTheme.purahtheme` or `MyTheme.json` (or via **Paste Theme JSON...**)
- **Asset bundle directory**: `MyTheme.purahtheme/` containing `theme.json` and optional `textures/`, `fonts/`, and `renderer.dylib`
- **Swift Theme Package directory**: Any folder containing `Package.swift`. Purah compiles it off the main actor (`swift build -c release`), stages the binary by SHA-256, verifies signature and ABI, packages `theme.json` + `renderer.dylib` + `textures/` + `fonts/` into a `.purahtheme/` bundle under `~/Library/Application Support/Purah/Themes/`, and registers the renderer immediately.

> **Test Isolation Rule**: Automated verification tests must always use a temporary directory and an isolated `UserDefaults(suiteName:)` — never write test artifacts into the user's real `~/Library/Application Support/Purah/Themes`.

---

## 1. Microkernel Architecture & Surface Rendering Pipeline

Purah abstracts all themed chrome into **5 standard surface slots (`PurahThemeSurfaceSlot`)**:

| Slot `rawValue` | UI Surface | Typical Role |
| :--- | :--- | :--- |
| `"drawerContainer"` | Main drawer card frame (composite drawers, stepped cards, mini preview stage) | Bezel-flush corner geometry, base fill, texture, outer drop shadows, perimeter trim |
| `"elevatedCard"` | Raised interior cards (`+Z`) | List items, grouped panels, telemetry cards |
| `"recessedWell"` | Recessed input slots & wells (`-Z`) | Search fields, text boxes, code wells (receives `isFocused`) |
| `"tactileButton"` | Tactile keycap buttons (`Keycap`) | Primary/secondary buttons, header tool buttons (receives `isHovered`/`isPressed`) |
| `"railBar"` | 8pt physical screen-edge rail strip | Edge highlight/shadow, crease, ticks, or custom rail overlays |

Every slot renders through the same deterministic bottom-to-top compositing stack:

```text
[1] Custom Underlay     ← Track 2 makeUnderlay(context:) (when bound & slot enabled)
[2] Parametric Base     ← Track 1 fill / backdropMode / texture / top sheen / outer & inner shadows
                          (skipped when chromeModes[slot] == "replaceAll")
[3] Content Layer       ← Host & plugin text, icons, interactive controls (always legible & clickable)
[4] Parametric Strokes  ← Track 1 multi-pass stroke stack
                          (skipped when chromeModes[slot] is "replaceStroke" or "replaceAll")
[5] Custom Overlay      ← Track 2 makeOverlay(context:) (when bound & slot enabled; strictly non-interactive)
```

**Built-in themes obey the exact same microkernel**: `Sheikah Slate` binds its `"purah.sheikah-runes"` renderer via `surfaceSpec.renderer` (protected from external shadowing by `ThemeRendererRegistry.isBuiltInRenderer`), while the other 3 built-in themes (`Liquid Native`, `Daylight Paper`, `Tactile Studio`) and the official `Purah-Market` example theme (`Obsidian Mono`) run purely on Track 1 `PurahThemeSurfaceSpec` with zero custom renderer overhead (`renderer == nil` takes an $O(1)$ fast-path skip with zero `GeometryReader` allocation, backed by `ThemeManager`'s $O(1)$ `stateRevision`-keyed `PurahSurfaceTokens` cache).

---

## 2. Track 1: Orthogonal Declarative Theme Packs (`.purahtheme` JSON & `.purahtheme/` Bundles)

### 2.1 Top-Level `PurahThemePack` Schema

| Field | Type | Required | Description |
| :--- | :--- | :---: | :--- |
| `schemaVersion` | `Int` | Recommended `3` | Schema version. Use `3` for packs authoring explicit `surfaceSpec` (`1` and `2` remain backward-compatible). |
| `id` | `String` | Yes | Unique theme identifier (reverse-DNS or kebab-case, e.g. `"studio.example.grid-slate"`). **Cannot** shadow the 4 built-in IDs: `liquid-native`, `sheikah-slate`, `daylight-paper`, `tactile-studio` (`obsidian-mono` is hosted on `Purah-Market` as the official example theme). |
| `name` | `String` | Yes | Non-empty display name. |
| `author` | `String` | No | Author attribution (default `"Community"`). |
| `version` | `String` | No | Semantic version string (default `"1.0.0"`). |
| `summary` | `String` | No | Concise one-line description shown in Market → Themes. |
| `materialPreset` | `String` | No | Legacy/fallback material tag: `"liquidGlass"` \| `"frostedTonal"` \| `"mattePaper"` \| `"slateNeon"` \| `"neumorphicSoft"`. |
| `borderStyle` | `String` | No | Legacy/fallback border tag: `"refractiveDoubleRim"` \| `"razorHairline"` \| `"bevelTactile"` \| `"runeAccent"` \| `"neumorphicExtruded"`. |
| `typographyStyle` | `String` | No | Base fallback font design: `"rounded"` \| `"sans"` \| `"monospaced"` \| `"serif"`. |
| `podAccentPolicy` | `String` | No | `"perPod"` (each pod keeps its own accent) or `"monochrome"` (all pods unify onto `primaryAccentHex`). |
| `geometry` | `PurahThemeGeometry` | No | Corner radii, drawer padding, and baseline border width. |
| `typography` | `PurahThemeTypography` | No | Font families, tracking, and section label casing. |
| `surfaceSpec` | `PurahThemeSurfaceSpec` | **Strongly Recommended** | Complete orthogonal surface specification (optics, texture, shadow stacks, stroke stacks, press kinematics, rail bar finish, optional renderer binding). |
| `bundledFonts` | `[String]` | No | Relative paths to fonts inside a `.purahtheme/` bundle (e.g. `["fonts/Display-Regular.otf"]`); supports `.ttf`, `.otf`, `.ttc`, `.otc`. |
| `customizableSettings` | `[PurahThemeSettingDescriptor]` | No | Custom list of sliders exposed in Purah's Tactility Editor. |
| `usesSystemSemanticPalette` | `Bool` | No | Default `false`. When `true` (used by built-in `liquid-native`), opts into dynamic macOS system semantic colors without theme-ID branching. |
| `dark` | `PurahThemeVariant?` | At least one | Dark appearance palette & terminal colors. Omitting `light` locks the theme to Dark (`fixedAppearanceMode = .dark`). |
| `light` | `PurahThemeVariant?` | At least one | Light appearance palette & terminal colors. Omitting `dark` locks the theme to Light (`fixedAppearanceMode = .light`). |

### 2.2 `dark` / `light` Variants (`PurahThemeVariant`)

All hex strings accept `#RGB`, `#RRGGBB`, or `#RRGGBBAA` (validated strictly on import; invalid hex strings fail with `invalidHexColor`):

| Field | Type | Description |
| :--- | :--- | :--- |
| `surface0Hex` ... `surface4Hex` | `String` | 5-step tonal surface ramp: `surface0` (settings canvas) → `surface1` (primary container) → `surface2` (elevated card) → `surface3` (recessed well/secondary) → `surface4` (highest elevation). |
| `drawerFillHex` / `drawerFillOpacity` | `String` / `Double` | Drawer background color & opacity (`0.0...1.0`; use `0.95...1.0` for `opaqueMatte`). |
| `cardFillHex` / `cardFillOpacity` | `String` / `Double` | Elevated interior card fill & opacity. |
| `controlFillHex` / `controlFillOpacity` | `String` / `Double` | Standard control fill & opacity. |
| `controlElevatedFillHex` / `controlElevatedFillOpacity` | `String` / `Double` | Elevated button/pill fill & opacity. |
| `hairlineBorderHex` / `hairlineBorderOpacity` | `String` / `Double` | Primary border base color & opacity (used by `colorRole: "border"`). |
| `specularBorderHex` / `specularBorderOpacity` | `String` / `Double` | Top/bevel highlight base color & opacity (used by `colorRole: "specularWhite"` / `"specularLight"`). |
| `primaryInkHex` / `secondaryInkHex` | `String` | Primary foreground text and secondary/muted caption ink. |
| `primaryAccentHex` | `String` | Global theme accent color. |
| `warningAccentHex` / `dangerAccentHex` / `successAccentHex` | `String` | Semantic status colors. |
| `auroraEnabled` / `auroraStrength` | `Bool` / `Double` | Optional subtle pod-tinted ambient aurora wash (`0.0...1.0`). |
| `glowEnabled` / `glowStrength` | `Bool` / `Double` | Glow enablement & intensity (also forwarded into `context.glowStrength`). |
| `shadowOpacity` / `shadowRadius` | `Double` | Baseline shadow metadata used by previews and fallbacks. |
| `podPalette` | `[String: String]` | Optional per-pod color overrides keyed by built-in pod IDs: `"ai"`, `"calendar"`, `"clipboard"`, `"shelf"`, `"vitals"`, `"music"`, `"notes"`, `"scripts"`, `"terminal"`, `"todo"`. Unspecified pods fall back to manifest defaults. |
| `terminal` | `PurahThemeTerminalPalette` | Embedded terminal palette: `foregroundHex`, `caretHex`, `selectionHex`, and `ansi16Hex` (16 ANSI colors; safely normalized if fewer than 16). |

### 2.3 Geometry & Typography (`geometry`, `typography`, `bundledFonts`)

#### `PurahThemeGeometry`
- `drawerOuterRadius` (default `10`): Floating corner radius for composite drawers (bezel-facing corners are squared automatically by the host).
- `steppedOuterRadius` (default `8`): Floating corner radius for stepped single-row chips.
- `drawerPadding` (default `10`): Interior drawer padding.
- `cardRadius` (default `8`): Interior elevated card corner radius.
- `controlRadius` (default `6`): Interior button and recessed well corner radius.
- `borderWidth` (default `0.8`): Baseline border stroke width in points.

#### `PurahThemeTypography`
- `displayFontFamily`: `String?` — Heading/title font name (accepts system aliases `"New York"`, `"SF Mono"`, `"SF Pro"`, `"SF Pro Rounded"`, or any installed/bundled macOS font Family Name or CoreText PostScript Name).
- `bodyFontFamily`: `String?` — Body text font family.
- `monoFontFamily`: `String?` — Monospaced numeric/code font family.
- `cjkFontFamily`: `String?` — Preferred font family under CJK locales when installed.
- `titleTracking`: `Double` — Heading letter spacing, clamped to `[-1.0, 4.0]` (default `0.0`).
- `labelTracking`: `Double` — Section label letter spacing, clamped to `[-1.0, 4.0]` (default `0.2`).
- `uppercaseSectionLabels`: `Bool` — Uppercase section headers when `true` (default `false`).

#### `bundledFonts`
Place `.ttf`, `.otf`, `.ttc`, or `.otc` font files inside `fonts/` within a `.purahtheme/` bundle and list their relative paths:
```json
"bundledFonts": [
  "fonts/MyDisplay-Bold.otf",
  "fonts/MyBody-Regular.ttf"
]
```
`PurahFontResolver` idempotently registers each bundled font process-wide via `CTFontManagerRegisterFontsForURL(..., .process, nil)` on import and theme activation. Reference the font by either its Family Name or CoreText PostScript Name (`kCTFontNameAttribute` / `kCTFontFamilyNameAttribute`) inside `typography`.

---

### 2.4 Orthogonal Surface Specification (`surfaceSpec` / `PurahThemeSurfaceSpec`)

`surfaceSpec` decouples every physical visual property into independent, composable primitives:

#### 1) Backdrop & Optical Properties
| Field | Type / Values | Default | Description |
| :--- | :--- | :---: | :--- |
| `backdropMode` | `"hudGlass"` \| `"frostedMaterial"` \| `"opaqueMatte"` | `"hudGlass"` | `hudGlass`: live behind-window blur (`NSVisualEffectView`); `frostedMaterial`: translucent frosted tint; `opaqueMatte`: solid matte surface with zero desktop blur (ideal for paper, metal, lacquer, slate, or studio surfaces). |
| `topLightSheenStrength` | `Double` (`0.0...1.0`) | `0.42` | Diagonal top-leading to bottom-trailing ambient light sheen intensity. Set `0.0` for completely flat lighting. |
| `sheenSpecularCrispness` | `Double` (`0.0...1.0`) | `0.42` | Specular falloff sharpness; values `>= 0.72` produce a tight brushed-metal highlight band. |
| `recessedFillStyle` | `"darkenedCutout"` \| `"tintedSameSurface"` | `"darkenedCutout"` | Recessed well fill strategy: `darkenedCutout` carves a darker well; `tintedSameSurface` keeps the same surface tone and relies on opposing inner shadows (ideal for molded/soft-relief surfaces). |
| `hudPillElevated` | `Bool` | `false` | Elevates header pill badges when `true`. |

#### 2) Surface Texture (`texture`: `PurahSurfaceTextureSpec`)
| Field | Type / Values | Default | Description |
| :--- | :--- | :---: | :--- |
| `generator` | `"none"` \| `"uniformGaussian"` \| `"anisotropicLinear"` \| `"organicFiber"` \| `"cellularEtch"` | `"none"` | Deterministic 128×128 seamless procedural noise generator cached in `PurahMaterialTextureCache`: `uniformGaussian` (fine matte grain), `anisotropicLinear` (horizontal brushed metal), `organicFiber` (paper/linen fibers), `cellularEtch` (mineral/slate etch). |
| `assetRelativePath` | `String?` | `null` | Optional bundle-relative tileable image path (e.g. `"textures/grain.png"`). Decoded once via ImageIO and cached in `PurahMaterialTextureCache`'s bounded `NSCache` (32 items / 48 MB, with URL memoization); takes precedence over `generator`. |
| `intensity` | `Double` (`0.0...1.0`) | `0.0` | Texture compositing strength (direct opacity for bundled assets; polarity-calibrated optical alpha for procedural tiles). |
| `scale` | `Double` (`0.5...2.0`) | `1.0` | Tile scaling factor (rendered at `2.0 / scale` Retina tiling density). |
| `blendMode` | `"overlay"` \| `"softLight"` \| `"multiply"` \| `"screen"` | `"overlay"` | SwiftUI blend mode for texture compositing. |

#### 3) Multi-Layer Shadow Stacks (`PurahShadowLayerSpec`)
`surfaceSpec` exposes 6 ordered `[PurahShadowLayerSpec]` arrays:
- `drawerOuterShadows` — Drawer exterior shadows
- `cardOuterShadows` — Elevated card exterior shadows (rendered as independent sibling shape fills via `PurahSeatedShadowStackBackground` so opposing light + dark shadows never muddy each other)
- `cardInnerShadows` — Elevated card interior cushion shadows (clipped inside the card)
- `wellOuterShadows` — Recessed well exterior shadows
- `wellInnerShadows` — Recessed well interior depth shadows (clipped inside the well)
- `buttonOuterShadows` — Tactile button exterior shadows

Each `PurahShadowLayerSpec` entry supports:

| Field | Type / Values | Default | Description |
| :--- | :--- | :---: | :--- |
| `colorRole` | `"ambientDark"` \| `"specularLight"` \| `"primaryInk"` \| `"accent"` \| `"customHex"` | `"ambientDark"` | Semantic shadow color source. |
| `customHex` | `String?` | `null` | Explicit hex color when `colorRole == "customHex"`. |
| `opacity` | `Double` (`0.0...1.0`) | `0.25` | Shadow opacity. |
| `radius` | `CGFloat` (`>= 0`) | `4.0` | Blur radius. **Setting `radius: 0` renders a crisp zero-blur hard offset shadow** without polarity attenuation. |
| `x` / `y` | `CGFloat` | `0.0` / `1.5` | Horizontal and vertical offset in points. |

#### 4) Multi-Pass Stroke Stacks (`PurahStrokePassSpec`)
`surfaceSpec` exposes 4 ordered `[PurahStrokePassSpec]` arrays drawn back-to-front:
- `drawerStrokes`
- `cardStrokes`
- `wellStrokes`
- `buttonStrokes`

Each `PurahStrokePassSpec` entry supports:

| Field | Type / Values | Default | Description |
| :--- | :--- | :---: | :--- |
| `colorRole` | `"border"` \| `"specularWhite"` \| `"primaryInk"` \| `"accent"` \| `"customHex"` | `"border"` | Semantic stroke color source. |
| `customHex` | `String?` | `null` | Explicit hex color when `colorRole == "customHex"`. |
| `width` | `CGFloat` (`>= 0`) | `1.0` | Stroke width in points. |
| `inset` | `CGFloat` | `0.0` | Inward padding offset in points (positive for inner double-rims, negative for outer contact rims). |
| `gradientMode` | `"uniform"` \| `"topDownSpecular"` \| `"diagonalPillow"` \| `"topBottomContact"` | `"uniform"` | `uniform`: solid perimeter; `topDownSpecular`: top catchlight fading downward; `diagonalPillow`: top-leading light to bottom-trailing dark (inverts when pressed); `topBottomContact`: bottom contact shadow or catchlight lip. |
| `primaryOpacity` | `Double` (`0.0...1.0`) | `1.0` | Start (or uniform) opacity. |
| `secondaryOpacity` | `Double` (`0.0...1.0`) | `1.0` | End opacity for gradient modes. |
| `dashPattern` | `[CGFloat]` | `[]` | Optional dash pattern (e.g. `[4.0, 2.5]`); empty array renders a solid stroke. |

#### 5) Press Kinematics (`kinematics`: `PurahPressKinematicsSpec`)
Controls hover and press motion on tactile buttons and interactive cards:
- `hoverScale` (`0.90...1.15`, default `1.0`)
- `pressScale` (`0.85...1.05`, default `0.965`)
- `pressOffsetX` (`-6.0...6.0`, default `0.0`)
- `pressOffsetY` (`-6.0...6.0`, default `0.6`)
- `hoverBorderBoost` (`0.0...1.0`, default `0.32`)

#### 6) Rail Bar Finish (`railBar`: `PurahRailBarFinishSpec`)
Controls the built-in finish on the 8pt edge rail strip:
- `leadingHighlightOpacity` (`0.0...1.0`, default `0.45`)
- `trailingShadowOpacity` (`0.0...1.0`, default `0.14`)
- `centerCreaseOpacity` (`0.0...1.0`, default `0.0`)
- `tickInterval` (`>= 0`, default `0.0` — `0` disables ticks)
- `tickOpacity` (`0.0...1.0`, default `0.0`)
- `innerPillowHighlightOpacity` (`0.0...1.0`, default `0.38`)

#### 7) Customizable Tactility Sliders (`customizableSettings`: `[PurahThemeSettingDescriptor]`)
Optional array of `{ key, title, minValue, maxValue, step }`. Valid `key` values:
`"grainIntensity"`, `"topLightSheenStrength"`, `"elevatedSpecularStrength"`, `"recessedInnerShadowStrength"`, `"drawerFillOpacity"`, `"auroraStrength"`, `"glowStrength"`, `"borderWidth"`.

### 2.5 `.purahtheme/` Directory Bundle Structure & Security Limits

```text
StudioGrid.purahtheme/
├── theme.json                 # Required PurahThemePack manifest (<= 2 MB)
├── textures/
│   └── fine-weave.png         # Optional, referenced via surfaceSpec.texture.assetRelativePath
├── fonts/
│   └── StudioSans-Medium.otf  # Optional, referenced via bundledFonts
└── renderer.dylib             # Optional Track 2 compiled renderer binary
```

**Security & Quota Rules (`ThemePackStore`)**:
- Single manifest JSON size `<= 2,000,000` bytes (2 MB).
- Total `.purahtheme/` bundle size `<= 20,000,000` bytes (20 MB), file count `<= 64`.
- All relative paths (`assetRelativePath`, `bundledFonts`) must be strictly relative: no leading `/` or `~`, no `\`, `.`, `..`, NUL bytes, or symlinks escaping the bundle root (otherwise rejected with `unsafeBundlePath`).

### 2.6 Minimal Style-Neutral Track 1 Example (`theme.json`)

```json
{
  "schemaVersion": 3,
  "id": "example.neutral.blueprint-grid",
  "name": "Blueprint Grid",
  "author": "Example Studio",
  "version": "1.0.0",
  "summary": "Clean matte architectural theme with crisp offset shadows and dashed card hairlines.",
  "materialPreset": "mattePaper",
  "borderStyle": "razorHairline",
  "typographyStyle": "sans",
  "podAccentPolicy": "perPod",
  "geometry": {
    "drawerOuterRadius": 8,
    "steppedOuterRadius": 6,
    "drawerPadding": 10,
    "cardRadius": 6,
    "controlRadius": 4,
    "borderWidth": 1.0
  },
  "typography": {
    "displayFontFamily": "SF Pro",
    "bodyFontFamily": "SF Pro",
    "monoFontFamily": "SF Mono",
    "cjkFontFamily": null,
    "titleTracking": 0.2,
    "labelTracking": 0.8,
    "uppercaseSectionLabels": true
  },
  "surfaceSpec": {
    "backdropMode": "opaqueMatte",
    "topLightSheenStrength": 0.12,
    "sheenSpecularCrispness": 0.40,
    "recessedFillStyle": "darkenedCutout",
    "hudPillElevated": false,
    "texture": {
      "generator": "uniformGaussian",
      "assetRelativePath": null,
      "intensity": 0.18,
      "scale": 1.0,
      "blendMode": "softLight"
    },
    "drawerOuterShadows": [
      { "colorRole": "ambientDark", "opacity": 0.30, "radius": 16, "x": 0, "y": 4 }
    ],
    "drawerStrokes": [
      { "colorRole": "border", "width": 1.0, "inset": 0.0, "gradientMode": "uniform", "primaryOpacity": 1.0, "secondaryOpacity": 1.0 }
    ],
    "cardOuterShadows": [
      { "colorRole": "primaryInk", "opacity": 0.16, "radius": 0, "x": 2, "y": 2 }
    ],
    "cardInnerShadows": [],
    "cardStrokes": [
      { "colorRole": "border", "width": 1.0, "inset": 0.0, "gradientMode": "uniform", "primaryOpacity": 0.9, "secondaryOpacity": 0.9 },
      { "colorRole": "accent", "width": 0.75, "inset": 2.5, "gradientMode": "uniform", "primaryOpacity": 0.30, "secondaryOpacity": 0.30, "dashPattern": [4, 3] }
    ],
    "wellOuterShadows": [],
    "wellInnerShadows": [
      { "colorRole": "ambientDark", "opacity": 0.28, "radius": 2.5, "x": 0, "y": 1.5 }
    ],
    "wellStrokes": [
      { "colorRole": "border", "width": 1.0, "inset": 0.0, "gradientMode": "uniform", "primaryOpacity": 0.85, "secondaryOpacity": 0.85 }
    ],
    "buttonOuterShadows": [
      { "colorRole": "primaryInk", "opacity": 0.18, "radius": 0, "x": 1.5, "y": 1.5 }
    ],
    "buttonStrokes": [
      { "colorRole": "border", "width": 1.0, "inset": 0.0, "gradientMode": "uniform", "primaryOpacity": 0.95, "secondaryOpacity": 0.95 }
    ],
    "kinematics": {
      "hoverScale": 1.0,
      "pressScale": 0.97,
      "pressOffsetX": 1.0,
      "pressOffsetY": 1.0,
      "hoverBorderBoost": 0.35
    },
    "railBar": {
      "leadingHighlightOpacity": 0.32,
      "trailingShadowOpacity": 0.20,
      "centerCreaseOpacity": 0.0,
      "tickInterval": 16,
      "tickOpacity": 0.22,
      "innerPillowHighlightOpacity": 0.14
    },
    "renderer": null
  },
  "dark": {
    "surface0Hex": "#0E131A",
    "surface1Hex": "#141B24",
    "surface2Hex": "#1B2430",
    "surface3Hex": "#10161E",
    "surface4Hex": "#243040",
    "drawerFillHex": "#141B24",
    "drawerFillOpacity": 0.98,
    "cardFillHex": "#1B2430",
    "cardFillOpacity": 0.98,
    "controlFillHex": "#10161E",
    "controlFillOpacity": 0.96,
    "controlElevatedFillHex": "#243040",
    "controlElevatedFillOpacity": 0.98,
    "hairlineBorderHex": "#89A4C7",
    "hairlineBorderOpacity": 0.32,
    "specularBorderHex": "#DCEBFF",
    "specularBorderOpacity": 0.26,
    "primaryInkHex": "#ECF3FB",
    "secondaryInkHex": "#9EB0C5",
    "primaryAccentHex": "#5BA4FF",
    "warningAccentHex": "#F5A623",
    "dangerAccentHex": "#F25F5C",
    "successAccentHex": "#34C77B",
    "auroraEnabled": false,
    "auroraStrength": 0.0,
    "glowEnabled": false,
    "glowStrength": 0.0,
    "shadowOpacity": 0.30,
    "shadowRadius": 16,
    "podPalette": {},
    "terminal": {
      "foregroundHex": "#ECF3FB",
      "caretHex": "#5BA4FF",
      "selectionHex": "#5BA4FF44",
      "ansi16Hex": [
        "#0E131A", "#F25F5C", "#34C77B", "#F5A623", "#5BA4FF", "#B48CF2", "#38C9D4", "#9EB0C5",
        "#5B6B7F", "#FF807D", "#58DE98", "#FFC25C", "#85BDFF", "#CCA9FF", "#64DCE6", "#ECF3FB"
      ]
    }
  },
  "light": {
    "surface0Hex": "#EEF3F8",
    "surface1Hex": "#F6F9FC",
    "surface2Hex": "#FFFFFF",
    "surface3Hex": "#E3EBF3",
    "surface4Hex": "#FFFFFF",
    "drawerFillHex": "#F6F9FC",
    "drawerFillOpacity": 0.98,
    "cardFillHex": "#FFFFFF",
    "cardFillOpacity": 0.99,
    "controlFillHex": "#E8EFF6",
    "controlFillOpacity": 0.98,
    "controlElevatedFillHex": "#FFFFFF",
    "controlElevatedFillOpacity": 1.0,
    "hairlineBorderHex": "#1F3A5F",
    "hairlineBorderOpacity": 0.28,
    "specularBorderHex": "#FFFFFF",
    "specularBorderOpacity": 0.85,
    "primaryInkHex": "#132238",
    "secondaryInkHex": "#4E627A",
    "primaryAccentHex": "#1D5FD6",
    "warningAccentHex": "#9A5B00",
    "dangerAccentHex": "#B82824",
    "successAccentHex": "#146B43",
    "auroraEnabled": false,
    "auroraStrength": 0.0,
    "glowEnabled": false,
    "glowStrength": 0.0,
    "shadowOpacity": 0.14,
    "shadowRadius": 12,
    "podPalette": {},
    "terminal": {
      "foregroundHex": "#132238",
      "caretHex": "#1D5FD6",
      "selectionHex": "#1D5FD628",
      "ansi16Hex": [
        "#132238", "#B82824", "#146B43", "#9A5B00", "#1D5FD6", "#6B42B8", "#0E6F78", "#4E627A",
        "#687D94", "#D13B37", "#1F8756", "#B36F00", "#2F75F0", "#8258D1", "#168B96", "#132238"
      ]
    }
  }
}
```

---

## 3. Track 2: Programmable Swift Theme Packages (`Package.swift` + `PurahExternalThemeSDK.swift`)

When declarative parameters are not enough and your theme calls for procedural SwiftUI `Canvas`, custom `Path` geometry, organic borders, or bespoke slot chrome, ship a standalone Swift Theme Package.

### 3.1 Package Layout & `Package.swift`

```text
MyCustomTheme/
├── Package.swift
├── theme.json                              # Optional if embedded via renderer.themePackJSON
├── textures/                               # Optional; auto-bundled during JIT install
├── fonts/                                  # Optional; auto-bundled during JIT install
└── Sources/
    └── MyCustomTheme/
        ├── PurahExternalThemeSDK.swift     # Copied verbatim from Purah
        └── MyCustomThemeRenderer.swift     # Your renderer + @_cdecl exports
```

`Package.swift` declares a zero-dependency Swift 6 `.dynamic` library:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MyCustomTheme",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MyCustomTheme",
            type: .dynamic,
            targets: ["MyCustomTheme"]
        )
    ],
    targets: [
        .target(
            name: "MyCustomTheme",
            dependencies: []
        )
    ]
)
```

### 3.2 Implementing `PurahExternalThemeRenderer`

`PurahExternalThemeSDK.swift` defines the zero-dependency renderer protocol:

```swift
@MainActor
public protocol PurahExternalThemeRenderer: Sendable {
    associatedtype UnderlayView: View = EmptyView
    associatedtype OverlayView: View = EmptyView

    /// Unique renderer identifier matching `surfaceSpec.renderer.rendererId`.
    nonisolated var id: String { get }

    /// Optional embedded `PurahThemePack` JSON. Return `nil` to load sibling `theme.json`.
    nonisolated var themePackJSON: String? { get }

    /// Surface slots that invoke `makeUnderlay(context:)`.
    nonisolated var underlaySlots: Set<PurahExternalSurfaceSlot> { get }

    /// Surface slots that invoke `makeOverlay(context:)`.
    nonisolated var overlaySlots: Set<PurahExternalSurfaceSlot> { get }

    @ViewBuilder func makeUnderlay(context: PurahExternalSurfaceContext) -> UnderlayView
    @ViewBuilder func makeOverlay(context: PurahExternalSurfaceContext) -> OverlayView
}
```

### 3.3 `PurahExternalSurfaceContext` & `PurahExternalDrawerShape`

Every view creation and quantized update supplies a `PurahExternalSurfaceContext`:

| Property | Type | Description |
| :--- | :--- | :--- |
| `themeId` | `String` | Active theme pack `id`. |
| `slot` | `PurahExternalSurfaceSlot` | Target surface slot (`.drawerContainer`, `.elevatedCard`, `.recessedWell`, `.tactileButton`, `.railBar`). |
| `width` / `height` / `size` | `CGFloat` / `CGSize` | Surface dimensions in points (quantized by the host to `0.5pt`). |
| `cornerRadius` | `CGFloat` | Corner radius for this surface slot. |
| `edge` | `PurahExternalScreenEdge?` | Anchored screen bezel edge (`.left`, `.right`, `.top`, `.bottom`, or `nil`). |
| `isDark` | `Bool` | Effective polarity (`true` for Dark, `false` for Light). |
| `isHovered` / `isPressed` / `isFocused` | `Bool` | Live interactive states (hover/press on buttons & cards, focus on wells). |
| `accentColor` / `accentColorHex` | `Color` / `String` | Active pod or theme accent color. |
| `primaryInkColor` / `primaryInkHex` | `Color` / `String` | Active primary foreground ink. |
| `surfaceFillColor` / `surfaceFillHex` | `Color` / `String` | Active slot base fill color. |
| `borderColor` / `borderColorHex` | `Color` / `String` | Active baseline border color. |
| `borderWidth` | `CGFloat` | Baseline stroke width (including any user Tactility Editor override). |
| `glowStrength` | `Double` | Effective glow intensity (`0.0...1.0`). |
| `seed` | `UInt64` | Deterministic FNV-1a seed derived from `themeId:slot` for repeatable procedural variation. |
| `params` | `[String: String]` | Custom key-value parameters forwarded verbatim from `surfaceSpec.renderer.params`. |
| `drawerShape` | `PurahExternalDrawerShape` | Host-matched `InsettableShape` that keeps bezel-facing corners square (`0pt`) and rounds only floating corners by `cornerRadius`. |

> **Bezel-Flush Geometry Rule**: On `.drawerContainer`, always trace or clip against `context.drawerShape` (and respect `context.edge` when placing corner details) so the edge anchored to the physical display bezel stays cleanly flush with zero gap or rounded notch.

### 3.4 Binding & `chromeModes` (`PurahThemeRendererBinding`)

Bind your renderer inside `surfaceSpec.renderer`:

```json
"renderer": {
  "rendererId": "example.neutral.corner-frame",
  "chromeModes": {
    "drawerContainer": "replaceStroke",
    "elevatedCard": "augment",
    "recessedWell": "augment",
    "tactileButton": "augment",
    "railBar": "augment"
  },
  "params": {
    "bracketLength": "10",
    "accentWeight": "1.2"
  }
}
```

The three `chromeModes` values:
- `"augment"` (default): Keeps all Track 1 fills, textures, shadows, and strokes; layers your `Underlay` and/or `Overlay` around them.
- `"replaceStroke"`: Keeps Track 1 fills, textures, and shadows, **suppresses** host `PurahStrokeStackOverlay` passes for that slot, and delegates perimeter strokes to your `Overlay`.
- `"replaceAll"`: **Suppresses** all Track 1 fills, textures, shadows, and strokes for that slot, giving your `Underlay` + `Overlay` complete ownership of surface chrome (content remains untouched).

### 3.5 Exporting C-ABI v1 Symbols via `PurahExternalThemeBridge`

`ThemeDynamicLoader` resolves the following C-ABI v1 (`PurahThemeABI.current == "1"`) symbols:

| `@_cdecl` Symbol | `PurahExternalThemeBridge` Helper | Requirement | Purpose |
| :--- | :--- | :---: | :--- |
| `purahThemeABIVersion` | `.abiVersion()` | **Required** | Returns `"1"`; incompatible versions are rejected before instantiation. |
| `purahThemeRendererId` | `.rendererId(renderer)` | **Required** | Returns unique renderer ID matching `surfaceSpec.renderer.rendererId`. |
| `purahThemePackJSON` | `.themePackJSON(renderer)` | Optional | Returns embedded `PurahThemePack` JSON; when omitted or `nil`, Purah reads sibling `theme.json`. |
| `purahThemeSupportedUnderlaySlotsMask` | `.underlayMask(renderer)` | Optional | `UInt32` bitmask of underlay slots (defaults to all slots if `CreateUnderlay` is exported). |
| `purahThemeSupportedOverlaySlotsMask` | `.overlayMask(renderer)` | Optional | `UInt32` bitmask of overlay slots (defaults to all slots if `CreateOverlay` is exported). |
| `purahThemeCreateSurfaceUnderlayView` | `.createUnderlayView(renderer, json:)` | At least one of Underlay / Overlay | Creates a retained underlay `NSView` from initial context JSON. |
| `purahThemeCreateSurfaceOverlayView` | `.createOverlayView(renderer, json:)` | At least one of Underlay / Overlay | Creates a retained overlay `NSView` from initial context JSON. |
| `purahThemeUpdateSurfaceView` | `.updateView(viewPtr, json:)` | **Strongly Recommended** | Pushes quantized context updates into the live hosted view in-place without recreating it. |

> **Note**: A renderer supplying one layer (Overlay or Underlay) typically exports **6** `@_cdecl` symbols (`ABIVersion`, `RendererId`, `PackJSON`, its `SlotsMask`, its `CreateSurface...View`, `UpdateSurfaceView`; 7 if also exporting the opposite mask), while renderers supplying both layers export all 8 symbols. External renderers cannot shadow built-in renderer IDs such as `"purah.sheikah-runes"` (`ThemeRendererRegistry.isBuiltInRenderer` rejects them with `cannotShadowBuiltInRenderer`). The host also checks placement-aware `rendersCustomChrome(for:placement:)` and attaches `.id("\(renderer.id):\(slot.rawValue):\(placement)")` so switching between renderer-backed themes resets SwiftUI view identity cleanly.

Minimal style-neutral Track 2 implementation:

```swift
import SwiftUI
import AppKit

struct CornerFrameRenderer: PurahExternalThemeRenderer {
    nonisolated var id: String { "example.neutral.corner-frame" }
    nonisolated var themePackJSON: String? { nil } // Loaded from sibling theme.json

    nonisolated var overlaySlots: Set<PurahExternalSurfaceSlot> {
        [.drawerContainer, .elevatedCard]
    }

    func makeOverlay(context: PurahExternalSurfaceContext) -> some View {
        let arm = CGFloat(Double(context.params["bracketLength"] ?? "") ?? 9.0)
        let lineWidth = CGFloat(Double(context.params["accentWeight"] ?? "") ?? 1.2)
        let ink = context.isHovered ? context.accentColor : context.borderColor

        ZStack {
            if context.slot == .drawerContainer {
                context.drawerShape
                    .strokeBorder(ink.opacity(0.65), lineWidth: max(0.8, context.borderWidth))
            }

            Canvas { graphics, size in
                guard size.width > arm * 3, size.height > arm * 3 else { return }
                let inset: CGFloat = 5
                let skipLeading = (context.slot == .drawerContainer && context.edge == .left)
                let skipTrailing = (context.slot == .drawerContainer && context.edge == .right)

                var path = Path()
                if !skipLeading {
                    path.move(to: CGPoint(x: inset, y: inset + arm))
                    path.addLine(to: CGPoint(x: inset, y: inset))
                    path.addLine(to: CGPoint(x: inset + arm, y: inset))
                }
                if !skipTrailing {
                    let rx = size.width - inset
                    let by = size.height - inset
                    path.move(to: CGPoint(x: rx - arm, y: by))
                    path.addLine(to: CGPoint(x: rx, y: by))
                    path.addLine(to: CGPoint(x: rx, y: by - arm))
                }
                graphics.stroke(
                    path,
                    with: .color(context.accentColor.opacity(context.isDark ? 0.85 : 0.72)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .allowsHitTesting(false)
    }
}

private let sharedRenderer = CornerFrameRenderer()

@_cdecl("purahThemeABIVersion")
public func purahThemeABIVersion() -> UnsafePointer<CChar> {
    PurahExternalThemeBridge.abiVersion()
}

@_cdecl("purahThemeRendererId")
public func purahThemeRendererId() -> UnsafePointer<CChar> {
    PurahExternalThemeBridge.rendererId(sharedRenderer)
}

@_cdecl("purahThemePackJSON")
public func purahThemePackJSON() -> UnsafePointer<CChar>? {
    PurahExternalThemeBridge.themePackJSON(sharedRenderer)
}

@_cdecl("purahThemeSupportedOverlaySlotsMask")
public func purahThemeSupportedOverlaySlotsMask() -> UInt32 {
    PurahExternalThemeBridge.overlayMask(sharedRenderer)
}

@_cdecl("purahThemeCreateSurfaceOverlayView")
@MainActor
public func purahThemeCreateSurfaceOverlayView(
    _ contextJSON: UnsafePointer<CChar>
) -> UnsafeMutableRawPointer? {
    PurahExternalThemeBridge.createOverlayView(sharedRenderer, json: contextJSON)
}

@_cdecl("purahThemeUpdateSurfaceView")
@MainActor
public func purahThemeUpdateSurfaceView(
    _ viewPtr: UnsafeMutableRawPointer,
    _ contextJSON: UnsafePointer<CChar>
) {
    PurahExternalThemeBridge.updateView(viewPtr, json: contextJSON)
}
```

### 3.6 Code Signing, SHA-256 Staging & Dynamic Library Residency
- Before calling `dlopen(..., RTLD_NOW | RTLD_LOCAL)`, `ThemeDynamicLoader` stages the `.dylib` via an atomic **SHA-256 `copy → hash → move`** flow into a read-only (`0o444`) content-addressed file (`tmp/purah-theme-dylibs/<sha256>.dylib`) to eliminate TOCTOU tampering, then verifies its code signature with `SecStaticCodeCheckValidity`. Binaries built by `ThemeJITCompiler` (`swift build -c release`) are signed automatically on Apple Silicon; if shipping a prebuilt `.purahtheme/renderer.dylib`, ensure it is signed (`codesign --force --sign - renderer.dylib` or a Developer ID certificate).
- For Swift runtime metadata safety, Purah intentionally keeps loaded Mach-O images resident rather than calling `dlclose`. Deleting an imported theme immediately unregisters its renderer from `ThemeRendererRegistry`; replacing an already-resident theme's `renderer.dylib` with a different SHA-256 throws `ThemeDynamicLoadError.restartRequired` and takes effect on the next app launch.

---

## 4. Performance, Ergonomic & Accessibility Guardrails

1. **Zero Idle CPU (No Continuous Timers in Static Surfaces)**:
   - Never use `TimelineView(.animation)`, `Timer.publish`, or `.repeatForever` animations inside `makeUnderlay` or `makeOverlay`. Surface chrome must be pure static, event-driven `Canvas` / `Shape` / `Path` rendering.
2. **Deterministic Procedural Variation**:
   - Seed any procedural perturbations or pattern offsets strictly from `context.seed` (using a deterministic PRNG such as SplitMix64 or LCG). Never call `Double.random` or `UUID()` inside `body` or `Canvas`, which causes flickering whenever state or hover updates.
3. **Hard Click-Through & 0.5pt Quantized Update Gate**:
   - The host wraps every external surface view in `PassThroughThemeHostContainerView` (`hitTest(_:) -> nil`, `noIntrinsicMetric`) and `.allowsHitTesting(false)` so theme chrome can never steal clicks, text focus, or edge hover corridors.
   - `HostedThemeSurfaceNSView` quantizes `width`, `height`, and `cornerRadius` to `0.5pt` increments (`quantizedForABI()`) and suppresses identical C-ABI updates — repeated identical or sub-0.25pt layout passes invoke **`0`** C-ABI updates. Never place interactive controls or gesture handlers in surface renderers.
4. **WCAG Contrast & Dual-Polarity Discipline**:
   - In every provided variant (`dark` and/or `light`), maintain `>= 4.5:1` contrast (ideally `>= 7:1`) for `primaryInkHex` against `drawerFillHex` and `cardFillHex`, and `>= 3.0:1` (ideally `>= 4.5:1`) for `secondaryInkHex` and `primaryAccentHex`.
   - Ensure all 16 colors in `terminal.ansi16Hex` remain legible on `drawerFillHex`.
   - If a design is authentically single-polarity, omit the other variant (`null`) so Purah locks appearance cleanly rather than shipping a low-contrast secondary polarity.
   - Keep overlay chrome anchored to perimeters, corners, or subtle low-opacity layers so inner text, inputs, and controls remain unobstructed.

---

## 5. Pre-Flight Verification Checklist

1. **[ ] Schema & Hex Validation**: Non-empty `id` (not colliding with the 4 built-in IDs: `liquid-native`, `sheikah-slate`, `daylight-paper`, `tactile-studio`), valid hex colors across all variants and `surfaceSpec` custom hexes, valid relative paths for any `assetRelativePath` and `bundledFonts`. When submitting to `Purah-Market`, run `python3 scripts/validate_catalog.py` to verify `sha256` parity.
2. **[ ] Bundle Quotas**: Manifest `<= 2 MB`; total `.purahtheme/` bundle `<= 20 MB` and `<= 64` files.
3. **[ ] Polarity & Contrast Audit**: Inspect Dark and Light variants across drawers, cards, recessed wells, buttons, rail bars, and terminal ANSI 16 output.
4. **[ ] Edge & Resize Geometry**: Verify Left and Right bezel-flush edges and minimum-to-preferred drawer heights have zero clipped corners or misaligned chrome.
5. **[ ] Track 2 Build & Hygiene** (if applicable): `swift build -c release` succeeds cleanly under Swift 6 strict concurrency; no `TimelineView`, timers, or non-deterministic randomness in surface views.
6. **[ ] Isolated Testing**: Any verification harness uses temporary directories and isolated `UserDefaults`, never touching `~/Library/Application Support/Purah`.
