# Project Purah — Official Plugin Development Guide

Welcome to plugin development for **Project Purah (macOS Magnetic Edge Rails & Ambient Ergonomic Kernel)**!
Purah features a modular, decoupled, and strictly type-safe plugin architecture that allows developers—and autonomous AI coding agents working in completely separate repositories with **zero access to Purah's host source code**—to build edge rail widgets and drawer cards with native physical tactility, automatic adaptation across all built-in, Purah-Market, and custom themes, 120 FPS fluid animations, and strict sandbox isolation.

---

## 0. Zero-Context AI Agent Quick-Bootstrap Contract

If you are an autonomous coding agent operating in a **standalone repository** with **no access to Purah's host source tree**, read this guide and `PurahExternalPluginSDK.swift` to compile, self-verify, and deliver a 100% compliant Purah plugin on the first attempt:

### Step 1 — Locate & Copy `PurahExternalPluginSDK.swift` Verbatim (Zero Host Repo Needed)
Resolve the single-file external SDK in the following priority order:
1. **Standard macOS Installation Path (Primary)**:
   `/Applications/Purah.app/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift`
2. **Fallback if Purah.app is Installed Elsewhere (Spotlight Bundle ID Lookup)**:
   ```bash
   APP_PATH=$(mdfind "kMDItemCFBundleIdentifier == 'com.rheatin.purah'" | head -n 1)
   cp -p "$APP_PATH/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift" Sources/<YourPluginTarget>/
   # Also bundled inside the PurahUI resource bundle at:
   # "$APP_PATH/Contents/Resources/Purah_PurahUI.bundle/Contents/Resources/Resources/PurahExternalPluginSDK.swift"
   ```
3. **If Working Inside the Purah Repository**:
   `Sources/PurahUI/Resources/PurahExternalPluginSDK.swift`

> **Mandatory Rule**: Copy `PurahExternalPluginSDK.swift` **unchanged** into `Sources/<YourPluginTarget>/PurahExternalPluginSDK.swift`. Never hand-roll, strip, or redeclare SDK types, bridge callbacks, or tactile surface primitives.

### Step 2 — Canonical `Package.swift`
External plugins compile as a zero-dependency Swift 6 `.dynamic` library linking only Apple system frameworks (`SwiftUI`, `AppKit`, `Foundation`, `Observation`):

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MyPurahPlugin",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MyPurahPlugin",
            type: .dynamic,
            targets: ["MyPurahPlugin"]
        )
    ],
    targets: [
        .target(
            name: "MyPurahPlugin",
            dependencies: [] // NEVER depend on PurahCore or PurahUI
        )
    ]
)
```

### Step 3 — Default Strategy Decision
- **Standalone External Repositories / Third-Party Authors / Autonomous Agents (Default)**: **ALWAYS use the Zero-Dependency C-ABI Bridge (`@_cdecl` + `PurahExternalPluginSDK.swift`)**. Purah compiles your Swift Package via `Dev: Load Package...` and loads the `.dylib` via `dlopen`.
- **Strategy A / Built-in Host Protocol (`PurahPodPlugin`)**: **ONLY** for core contributors adding built-in modules directly inside Purah's own repository (`Sources/PurahUI/Plugins/BuiltIn/`). Never `import PurahCore` or `import PurahUI` from a standalone package.

---

## 1. Architecture Overview & Core Design Principles

Purah consists of three decoupled modules:
- **`PurahCore`**: Base data models, ergonomic auto-layout (`PurahWorkspaceStore.resolvedPhysicalLayout` + `SpringConstraintSolver`), system services, and isolated storage (`ScopedPluginStorage`).
- **`PurahUI`**: SwiftUI view hierarchy, plugin protocol (`PurahPodPlugin`), runtime context (`PurahPluginContext`), theme engine (`PurahThemePack` / `PurahSurfaceTokens`), and dynamic loader (`PluginDynamicLoader`).
- **`PurahApp`**: AppKit window lifecycle (`AmbientRailWindow`), high-sensitivity edge monitor (`EdgeMouseMonitor`), and multi-screen coordinator.

### Core Design Principles (Golden Rules):
1. **Swift 6 Concurrency Safety**: All UI and state types are annotated with `@MainActor` and conform to `Sendable` across task boundaries.
2. **Host-Owned Rail & Chrome Rule (Mandatory)**:
   - **Plugins NEVER draw custom 8pt edge rail bars**: The 8pt physical edge rail bar (both composite and stepped chips) is 100% rendered by the host (`PurahUI`). Never return custom `NSView`s, text, or icons for the 8pt rail! Instead, plugins describe rail state via data models (`purahRailBarStateJSON` and `purahSteppedItemsJSON` over C-ABI, or `PurahRailBarDescriptor` in Swift).
   - **Plugins NEVER draw card backgrounds, headers, or pin/gear buttons**: Whether in a composite drawer card, a stepped single-row chip card, or a `+N more` merged overview card, the outer backdrop (`.liquidDrawerBackground`), edge-flush shape, header row, icon block, and trailing gear/pin tools (`PurahDrawerHeaderTools`) are 100% rendered by the host. Plugins supply **content-only body views** and declarative header descriptors (`purahHeaderAccessoryJSON` / `purahHeaderTrailingItemsJSON`).
   - **Never bypass the tactile theme engine**: Never use `.ultraThinMaterial`, `.regularMaterial`, `.thinMaterial`, `.thickMaterial`, `.glassEffect`, or custom ad-hoc outer shadows inside plugin views. Express raised cards, sunken inputs, and keycap buttons exclusively via `PurahExternalElevatedCard`, `PurahExternalRecessedField`, and `PurahExternalTactileButton`.
3. **Host Geometry Clamping & Non-Clipping Invariant**:
   - `minimumDrawerHeight` in the manifest is clamped by the host to the **`>= 120.0` pt** ergonomic floor; **`preferredDrawerHeight` MUST be strictly greater than `minimumDrawerHeight`** (the host enforces at least `minimumDrawerHeight + 24.0` pt — never set them equal!).
   - The host wraps external plugin body views in `PurahClampedPluginContainerView` (`clipsToBounds = true` + an adaptive zero-chrome flipped `NSScrollView`) strictly bounded to `slotHeight` minus header/padding. Your views MUST render cleanly at `minimumDrawerHeight` without clipped buttons, squashed labels, or overflowing content. For standard lists and `+N more` overview drawers, prefer returning a plain `VStack` so the host provides uniform scrolling and clamping automatically; when your layout needs pinned headers/footers around a scrollable region, `ScrollView(.vertical)` is also safely supported (the host detects the inner vertical `NSScrollView` and hands it exact viewport bounds without nested-scroll deadlock). Never hardcode fixed heights exceeding `minimumDrawerHeight`.
4. **Physical Co-Planar Height Rule**: When a single-card drawer slides out, its height matches its parent rail bar pixel-for-pixel (`drawerHeight == barHeight`), preventing visual detachment.
5. **Default Composite Principle**: Decomposition is always opt-in. Plugins start in **Composite Mode** (`defaultDecomposed` omitted or `false`) unless stepped-on-first-mount is genuinely intended. User toggles in the Live Rail Sculptor (`⌃⌥E`) or Settings are persisted by the host and always override manifest defaults.
6. **Namespaced Storage & Disk Persistence Rule**: Never write un-namespaced keys to `UserDefaults.standard`. Prefix every key with `purah.plugin.<pluginId>.<key>`, and store large files or caches under `context.storageDirectoryPath` (`~/Library/Application Support/Purah/Plugins/<pluginId>/`).

### Two Development Tracks

| Dimension | Track A: Standalone External Plugin (Default for Third-Party & AI Agents) | Track B: Built-in Host Plugin (Purah Core Contributors Only) |
| :--- | :--- | :--- |
| **Audience** | Third-party developers, community creators, standalone AI agents | Purah core maintainers adding built-in pods inside the main repo |
| **Dependencies** | **Zero host dependencies** — links only native `SwiftUI`, `AppKit`, `Foundation`, `Observation` | Links directly against `PurahCore` and `PurahUI` |
| **Setup** | Standard Swift Package (`.dynamic` library) + verbatim `PurahExternalPluginSDK.swift` | New Swift file under `Sources/PurahUI/Plugins/BuiltIn/` |
| **Contract** | `@_cdecl` C-ABI symbols + `PurahExternalContext` + `PurahHostBridge.shared` | Conform to `PurahPodPlugin` and `PurahPodCapabilityProvider` |
| **Theme & Tactility** | `PurahExternalElevatedCard`, `PurahExternalRecessedField`, `PurahExternalTactileButton`, `context.theme`, and live `purahUpdateContext` reactivity | Internal `PurahSurfaceTokens`, `PurahRecessedWell`, `PurahAdaptiveTierDrawer`, `PurahSettingsControls` |
| **Hot Reload** | Purah Settings → **`Dev: Load Package...`** (JIT build, signature check, `dlopen` mount, **`Rebuild`**) | Rebuild and run Purah (`./build.sh` or Xcode) |
| **Distribution** | Compiled `.dylib` or standalone Swift Package repository | Merged into `main` and shipped inside `Purah.app` |

---

## 2. Plugin Metadata Manifest (`PurahPluginManifest`)

Every plugin provides a static manifest (exported via `@_cdecl("purahPluginManifestJSON")` as a UTF-8 JSON C-string in C-ABI plugins, or `nonisolated var manifest: PurahPluginManifest` in built-ins):

```swift
public struct PurahPluginManifest: Identifiable, Codable, Sendable, Equatable {
    public let id: String                        // Unique ID (1~64 chars: A-Z a-z 0-9 . _ -, no leading dot, no '..' or '/'; reverse-DNS e.g. "com.myorg.pomodoro")
    public var displayName: String               // Display name in UI
    public var systemIcon: String                // SF Symbols icon name, e.g. "flame.fill"
    public var author: String                    // Author or organization name
    public var version: String                   // Semantic version string, e.g. "1.0.0"
    public var description: String               // Concise plugin description
    public var defaultEdge: MountEdge            // Default screen edge: "left" or "right"
    public var preferredZone: ZoneType           // Ergonomic zone: "glance" (top), "goldenAction" (center), "quickFlick" (bottom)
    public var ergonomicWeight: Double           // Elastic layout weight, typically 20.0 ~ 50.0
    public var minLengthRatio: Double            // Minimum height ratio along screen height, e.g. 0.15
    public var defaultColorHex: String           // Brand accent color hex, e.g. "#FF6B6B"
    public var defaultDrawerWidth: Double        // Expanded drawer width (260~320pt for standard cards, up to 520pt for wide tools)
    public var category: PluginFootprintCategory // "Lightweight" | "System Service" | "Heavy / Metal GPU"
    public var permissions: [PluginPermission]   // Required system permissions (see table below)
    public var website: String?                  // Optional homepage URL
    public var tags: [String]                    // Search & category tags
    public var isCommunity: Bool                 // Set to true for third-party/community plugins
    public var downloadUrl: String?              // Optional download URL
    public var minimumDrawerHeight: Double?      // Composite drawer minimum height (clamped to >= 120.0pt ergonomic floor)
    public var preferredDrawerHeight: Double?    // Composite drawer preferred hover height (must be > minimumDrawerHeight; host enforces >= +24.0pt)
    public var defaultDecomposed: Bool?          // Whether to start in Stepped Chips mode by default (requires purahSteppedItemsJSON)
    public var pollingInterval: Double?          // Host-managed polling interval in seconds (requires purahOnPollingTick)
    public var usesAI: Bool                      // Whether the plugin may call PurahHostBridge.shared.askAI (default false)
    public var supportsAlerts: Bool              // Whether the pod triggers edge/toast/sound alerts (default false)
    public var alertStyle: PluginAlertStyle?     // Default edge alert style: "breathingBeacon" | "sonarWave" | "subtleGlow"
}
```

### Manifest JSON Quick Reference (`purahPluginManifestJSON`)

| JSON Field | Type | Valid String Values / Constraints |
| :--- | :--- | :--- |
| `id` | `String` (**Required**) | `1...64` chars (`A-Za-z0-9._-`), no leading `.`, no `..` or `/`, must not collide with built-in IDs (`vitals`, `scripts`, `terminal`, `notes`, `shelf`, `music`, `calendar`, `todo`, `clipboard`, `ai`) |
| `displayName` | `String` (**Required**) | Human-readable display title |
| `systemIcon` | `String` (**Required**) | Valid SF Symbols name |
| `author` | `String` (**Required**) | Author or organization |
| `version` | `String` (**Required**) | Semantic version string (e.g. `"1.0.0"`) |
| `description` | `String` (**Required**) | Short description shown in Marketplace & Settings |
| `defaultEdge` | `String` (**Required**) | `"left"` \| `"right"` |
| `preferredZone` | `String` (**Required**) | `"glance"` \| `"goldenAction"` \| `"quickFlick"` |
| `ergonomicWeight` | `Double` (**Required**) | Recommended `20.0 ... 50.0` |
| `minLengthRatio` | `Double` (**Required**) | Recommended `0.10 ... 0.25` |
| `defaultColorHex` | `String` (**Required**) | `"#RRGGBB"` |
| `defaultDrawerWidth` | `Double` (Optional, default `260.0`) | Recommended `260.0 ... 520.0` |
| `category` | `String` (Optional, default `"Lightweight"`) | `"Lightweight"` \| `"System Service"` \| `"Heavy / Metal GPU"` |
| `permissions` | `[String]` (Optional, default `[]`) | `"Calendar"`, `"Reminders"`, `"Microphone"`, `"Apple Music"`, `"Shell Execution"`, `"Mach Telemetry"`, `"File System"`, `"Clipboard"` (unknown future names land in `unsupportedPermissions` without failing manifest load) |
| `minimumDrawerHeight` | `Double?` (Optional) | Must be `>= 120.0` (values below 120 are clamped up to 120.0) |
| `preferredDrawerHeight` | `Double?` (Optional) | Must be strictly `> minimumDrawerHeight` (recommended `>= minimumDrawerHeight + 60`; host enforces `>= +24.0`) |
| `defaultDecomposed` | `Bool?` (Optional) | `true` \| `false` (omitted behaves as `false` per Default Composite Principle) |
| `pollingInterval` | `Double?` (Optional) | Host-managed timer interval in seconds (requires `purahOnPollingTick`) |
| `usesAI` | `Bool` (Optional, default `false`) | Must be `true` to invoke `PurahHostBridge.shared.askAI` |
| `supportsAlerts` | `Bool` (Optional, default `false`) | Registers the pod in the per-pod Alert Settings list (`isAlertMasterEnabled` → `alertChannels` → `podAlertChannels`) |
| `alertStyle` | `String?` (Optional) | `"breathingBeacon"` \| `"sonarWave"` \| `"subtleGlow"` |

---

## 3. ABI v3 Tactile Surfaces & Automatic Multi-Theme Adaptation (Essential)

Purah ships **4 built-in theme packs** (with **Obsidian Mono** hosted on [`Purah-Market`](https://github.com/rheatin/Purah-Market) as the official example theme) and supports user-imported **`.purahtheme` / `.purahtheme/`** custom packs:

| Theme ID (`themeId`) | Source | Material Preset (`materialPreset`) | Border Style (`borderStyle`) | Surface Physics Character |
| :--- | :--- | :--- | :--- | :--- |
| `liquid-native` (Liquid Native) | Built-in | `liquidGlass` | `refractiveDoubleRim` | Refractive double-highlight glass rim, translucent `hudGlass` backdrop |
| `sheikah-slate` (Sheikah Slate) | Built-in | `slateNeon` | `runeAccent` | Etched stone slate grain, glowing cyan rune conduit inset (`etchedSlate`) |
| `daylight-paper` (Daylight Paper) | Built-in | `mattePaper` | `bevelTactile` | Warm cotton paper letterpress bevel, paper bookmark rail finish (`cottonPaper`) |
| `tactile-studio` (Tactile Studio) | Built-in | `neumorphicSoft` | `neumorphicExtruded` | Zero-clip neumorphic dual-sided shadows, inner pillow cushion (`ceramicMatte`) |
| `obsidian-mono` (Obsidian Mono) | Purah-Market Example | `frostedTonal` | `razorHairline` | CNC anodized metal grain, razor-sharp diamond chamfer (`anodizedMetal`) |

### Zero Theme-Branch Rule
**NEVER write `if themeId == "sheikah-slate"` or hardcode per-theme colors/materials.**
1. The host already owns the **drawer backdrop (`.liquidDrawerBackground`)**, **8pt rail bar**, and **header chrome**.
2. Inside your drawer body, express spatial elevation (**`+Z` raised**, **`-Z` recessed**, **`Keycap` button**) exclusively using the three SDK primitives in `PurahExternalPluginSDK.swift` and read semantic tokens from `context.theme` (`PurahExternalThemeTokens`). Your plugin will **automatically adapt to all built-in themes, Purah-Market themes, AND any future `.purahtheme` / `.purahtheme/` pack** with zero extra code.

### 3.1 The Three Tactile SDK Primitives

1. **Raised Information Card (`+Z`) — `PurahExternalElevatedCard`**
   ```swift
   PurahExternalElevatedCard(context: session.context, cornerRadius: nil) {
       // Card content (automatically receives 10pt padding)
   }
   ```
   - Driven purely by ABI v3 parametric `theme?.resolvedSurfaceSpec`: automatically renders top light sheen (`topLightSheenStrength` / `sheenSpecularCrispness`), multi-layer outer shadows (`PurahExternalSeatedShadowStackBackground`), inner shadows (`PurahExternalInnerShadowStackOverlay`), and multi-pass strokes (`PurahExternalStrokeStackOverlay`) with zero per-theme branching. Pass `cornerRadius: nil` to follow `theme?.cardRadius` automatically.

2. **Sunken Input / Search Well (`-Z`) — `PurahExternalRecessedField`**
   ```swift
   @FocusState private var isSearchFocused: Bool

   PurahExternalRecessedField(context: session.context, cornerRadius: nil, isFocused: isSearchFocused) {
       HStack(spacing: 6) {
           Image(systemName: "magnifyingglass")
               .foregroundColor(isSearchFocused ? accentColor : secondaryInk)
           TextField("Search or filter...", text: $query)
               .textFieldStyle(.plain)
               .focused($isSearchFocused)
       }
   }
   ```
   - Driven purely by `resolvedSurfaceSpec`: renders `recessedFillStyle` (`darkenedCutout` / `tintedSameSurface`), `wellInnerShadows`, `wellStrokes`, and focus ring (`primaryAccent`) automatically for every theme.

3. **Tactile Keycap Button (`Keycap`) — `PurahExternalTactileButton`**
   ```swift
   PurahExternalTactileButton(context: session.context) {
       PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
       state.increment()
   } label: {
       Label("Increment", systemImage: "plus")
           .font(.system(size: 11, weight: .semibold, design: fontDesign))
           .foregroundColor(accentColor)
   }
   ```
   - Automatically uses `theme?.controlElevatedFill`, `theme?.controlRadius`, and `resolvedSurfaceSpec.kinematics` (press scale/offset, hover border boost, button shadow/stroke stacks), while respecting `accessibilityReduceMotion`.

### 3.2 Exact `PurahExternalThemeTokens` & `PurahExternalContext` Signatures

These definitions match `PurahExternalPluginSDK.swift` verbatim (ABI v3, backward-compatible with v1/v2 hosts):

```swift
public struct PurahExternalThemeTokens: Codable, Equatable, Sendable {
    public let themeId: String
    /// `"liquidGlass" | "frostedTonal" | "mattePaper" | "slateNeon" | "neumorphicSoft"`
    public let materialPreset: String
    /// `"refractiveDoubleRim" | "razorHairline" | "bevelTactile" | "runeAccent" | "neumorphicExtruded"`
    public let borderStyle: String
    /// `"rounded" | "sans" | "monospaced" | "serif"`
    public let typographyStyle: String
    public let surface0Hex: String
    public let cardFillHex: String
    public let cardFillOpacity: Double
    public let controlFillHex: String
    public let controlFillOpacity: Double
    public let hairlineBorderHex: String
    public let hairlineBorderOpacity: Double
    public let primaryInkHex: String
    public let secondaryInkHex: String
    public let primaryAccentHex: String
    public let warningAccentHex: String
    public let dangerAccentHex: String
    public let successAccentHex: String
    public let cardRadius: Double
    public let controlRadius: Double
    public let borderWidth: Double
    public let displayFontFamily: String?
    public let bodyFontFamily: String?
    public let monoFontFamily: String?
    public let cjkFontFamily: String?
    public let titleTracking: Double
    public let labelTracking: Double
    public let uppercaseSectionLabels: Bool
    // Additive ABI v2 surface physics & tactile tokens
    public let backdropMode: String?                  // "hudGlass" | "frostedMaterial" | "opaqueMatte"
    public let grainKind: String?                     // "none" | "anodizedMetal" | "cottonPaper" | "etchedSlate" | "ceramicMatte"
    public let grainIntensity: Double?
    public let topLightSheenStrength: Double?
    public let elevatedSpecularStrength: Double?
    public let elevatedBottomShadowStrength: Double?
    public let recessedInnerShadowStrength: Double?
    public let railFinish: String?                    // "glassSheath" | "machinedMetal" | "etchedRunes" | "paperBookmark" | "moldedSilicone"
    public let specularBorderHex: String?
    public let specularBorderOpacity: Double?
    public let controlElevatedFillHex: String?
    public let controlElevatedFillOpacity: Double?
    // Additive ABI v3 orthogonal parametric surface spec
    public let surfaceSpec: PurahExternalSurfaceSpec?

    // Built-in convenience accessors in PurahExternalPluginSDK.swift:
    public var resolvedSurfaceSpec: PurahExternalSurfaceSpec
    public var cardFill: Color
    public var controlFill: Color
    public var controlElevatedFill: Color
    public var hairlineBorder: Color
    public var specularBorder: Color
    public var resolvedTopLightSheenStrength: Double
    public var resolvedElevatedSpecularStrength: Double
    public var resolvedElevatedBottomShadowStrength: Double
    public var resolvedRecessedInnerShadowStrength: Double
    public var primaryInk: Color
    public var secondaryInk: Color
    public var primaryAccent: Color
    public var warningAccent: Color
    public var dangerAccent: Color
    public var successAccent: Color
    public var fontDesign: Font.Design
}

public struct PurahExternalContext: Codable, Sendable {
    public let pluginId: String
    public let edge: String            // "left" or "right"
    public let railWidth: Double
    public let slotHeight: Double
    public let drawerWidth: Double
    public let isExpanded: Bool
    public let isPinned: Bool
    public let isDark: Bool
    public let accentColorHex: String
    public let storageDirectoryPath: String
    public let visibleSubItemIds: [String]  // Exclude these in +N more overview drawers
    public let isDecomposed: Bool
    public let paletteStyle: String
    public let primaryAccentHex: String
    public let borderColorHex: String
    public let grantedPermissions: [String]
    public let theme: PurahExternalThemeTokens?

    public static func decode(from cString: UnsafePointer<CChar>) -> PurahExternalContext?
}
```

### 3.3 CRITICAL Live-Reactivity Pattern (`purahUpdateContext` + `@Observable` `PluginViewSession`)

When the user switches themes, toggles Dark/Light mode, drags tactility sliders, pins/unpins a drawer, or resizes a pod while the drawer is open, the host does **NOT** recreate your `NSHostingView`. Instead, it pushes the updated `PurahExternalContext` JSON to `@_cdecl("purahUpdateContext")`.

Attach a weak-keyed `@Observable` session object to each `NSHostingView` so every context update re-renders SwiftUI **on the exact same frame** and releases automatically when the view dismantles:

```swift
import SwiftUI
import AppKit
import Observation

@MainActor
@Observable
final class PluginViewSession {
    var context: PurahExternalContext?

    init(context: PurahExternalContext? = nil) {
        self.context = context
    }

    // weakToStrongObjects cleans up automatically when AppKit deallocates the NSHostingView
    private static let sessions = NSMapTable<NSView, PluginViewSession>.weakToStrongObjects()

    static func retain<V: View>(
        context: PurahExternalContext? = nil,
        @ViewBuilder makeView: (PluginViewSession) -> V
    ) -> UnsafeMutableRawPointer {
        let session = PluginViewSession(context: context)
        let pointer = PurahViewHost.retain(makeView(session))
        let view = Unmanaged<NSView>.fromOpaque(pointer).takeUnretainedValue()
        sessions.setObject(session, forKey: view)
        return pointer
    }

    static func update(viewPtr: UnsafeMutableRawPointer, context: PurahExternalContext) {
        // ALWAYS use takeUnretainedValue() — NEVER takeRetainedValue()!
        let view = Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()
        sessions.object(forKey: view)?.context = context
    }
}

@MainActor
@_cdecl("purahCreateDrawerViewWithContext")
public func purahCreateDrawerViewWithContext(contextJSON: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
    let context = PurahExternalContext.decode(from: contextJSON)
    return PluginViewSession.retain(context: context) { session in
        MyDrawerView(session: session)
    }
}

@MainActor
@_cdecl("purahUpdateContext")
public func purahUpdateContext(viewPtr: UnsafeMutableRawPointer, contextJSON: UnsafePointer<CChar>) {
    guard let context = PurahExternalContext.decode(from: contextJSON) else { return }
    PluginViewSession.update(viewPtr: viewPtr, context: context)
}
```

---

## 4. Complete C-ABI Reference & Wire Schemas (Track A: External Plugins)

### 4.1 Complete C-ABI Symbol Table (`dlsym` Entry Points)

| C-ABI Symbol | Signature | Required / Optional | Purpose |
| :--- | :--- | :--- | :--- |
| `purahPluginManifestJSON` | `() -> UnsafePointer<CChar>` | **Required** | Static JSON manifest string |
| `purahPluginABIVersion` | `() -> UnsafePointer<CChar>` | **Recommended** | Returns `"1"` |
| `purahSetHostActionBridge` | `(PurahABIHostActionCallback) -> Void` | **Recommended** | Host action callback bridge (already implemented inside `PurahExternalPluginSDK.swift`) |
| `purahCreateDrawerViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | **Required** | Returns retained `NSHostingView` pointer for the **composite drawer body content** |
| `purahCreateDrawerView` | `() -> UnsafeMutableRawPointer` | Optional | Context-free fallback factory |
| `purahUpdateContext` | `(UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void` | **Strongly Recommended** | Pushes updated `PurahExternalContext` into an existing view (`takeUnretainedValue()`) |
| `purahRailBarStateJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Recommended | Returns `PurahExternalRailBarState` JSON (`"solid"`, `"gauge"`, or `"segmented"`) for the composite 8pt edge rail bar |
| `purahHeaderAccessoryJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `PurahExternalHeaderAccessory` JSON (badge or dropdown menu next to title) |
| `purahHeaderTrailingItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `[PurahExternalHeaderTrailingItem]` JSON (20×20pt trailing header buttons/menus) |
| `purahOnHeaderAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | Optional | `(contextJSON, actionIdPtr)` — handles header menu option or trailing button clicks |
| `purahSettingsSchemaJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | **Recommended** | Returns `[PurahExternalSettingSection]` JSON for native host-rendered Layer 2 settings |
| `purahOnSettingChanged` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | **Recommended** | `(contextJSON, key, value)` — declarative setting mutation callback |
| `purahCreateSettingsViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | Optional | Custom Layer 3 settings `NSView` factory (compose with `PurahExternalSettingsCard`) |
| `purahCreateSettingsView` | `() -> UnsafeMutableRawPointer` | Optional | Context-free fallback settings view factory |
| `purahSteppedItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `[PurahExternalSubItem]` JSON to enable Stepped Chips mode |
| `purahDecomposedPolicyJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `PurahExternalDecomposedPolicy` JSON (read once at load) |
| `purahCreateSteppedRowAccessoryWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | Optional | `(contextJSON, subItemId)` → compact inline row action placed to the left of `⚙️ 📌`; return `nil` for unknown id |
| `purahCreateSteppedDrawerContentWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | Optional | `(contextJSON, subItemId)` → progressive-disclosure body rendered below the host row when stretched tall (`>= 48pt`); return `nil` for unknown id |
| `purahCreateOverviewDrawerContentWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | Optional | Content-only view for the `+N more` merged overview drawer (exclude `context.visibleSubItemIds`; never draw a second header) |
| `purahOnRailBarTapWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32` | Optional | `(contextJSON, subItemId)` tap handler; return `1` if handled, `0` for default host expand + haptic |
| `purahOnRailBarTap` | `() -> Void` | Optional | Context-free rail tap handler |
| `purahOnMount` / `purahOnUnmount` | `() -> Void` | Optional | Lifecycle hooks when mounted or unmounted from a rail |
| `purahDynamicBarColorHex` / `purahDynamicAccentColorHex` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Live `"#RRGGBB"` color override for rail bar or drawer accent |
| `purahOnPollingTick` | `(UnsafePointer<CChar>) -> Void` | Optional | Host-managed timer tick (requires `pollingInterval` in manifest; never spawn private `Timer`s) |
| `purahHandleAIResponse` | `(UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void` | Optional | `(requestId, answer, error)` return leg for `PurahHostBridge.shared.askAI` |

> ⚠️ **Pointer & ARC Memory Safety**:
> 1. For static C-strings (ABI version, manifest JSON, fixed color hexes), always use Swift 6 thread-safe `PurahCStringPool.internStatic(_:)`. For dynamic JSON responses, use `.toCString()` or `.encodeListToCString(...)` (backed by `PurahCStringPool.publishTransient(_:)`, a 64-slot ring buffer). **Never** return a dangling pointer from `String.withCString`, and avoid relying on `(string as NSString).utf8String` autorelease pools!
> 2. In `purahUpdateContext`, always unwrap `viewPtr` with `Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()` — **never** `takeRetainedValue()`.

### 4.2 JSON Wire Schemas & SDK Models

#### 1. Composite Rail Bar State (`PurahExternalRailBarState` -> `purahRailBarStateJSON`)
```swift
PurahExternalRailBarState(
    style: "gauge",                    // "solid" | "gauge" | "segmented"
    colorHex: "#FF6B6B",
    hasContent: true,                  // false dims bar opacity to 0.40
    isGradient: false,
    ratio: 0.65,                       // 0.0 ... 1.0 (for single-segment "gauge")
    isAlerting: false,
    segments: nil,                     // or [PurahExternalGaugeSegment(id: "cpu", ratio: 0.7, colorHex: "#00E5A3", isAlerting: false)]
    minimumVisibleFill: 4.0,
    accessibilityValueLabel: "65%"
).toCString()
```

#### 2. Stepped Sub-Items (`[PurahExternalSubItem]` -> `purahSteppedItemsJSON`)
```swift
PurahExternalSubItem(
    id: "com.example.focus-deep",      // Non-empty unique ID
    title: "Deep Work",                // Non-empty title
    subtitle: "50 min session",
    systemIcon: "timer",
    badge: "50m",
    state: "normal",                   // "normal" | "ongoing" | "alerting" | "inactive" | "running"
    gaugeRatio: 0.8,                   // 0.0 ... 1.0
    gaugeStyle: "solid",               // "solid" | "segmented" | "wave" | "none"
    gaugeValue: nil,
    showsRowFill: false,
    tintColorHex: "#FF6B6B",
    isPinned: false
)
```
> **Stepped Card & Overview Rules**:
> - The host renders the 8pt rail chip indicator, the `liquidDrawerBackground` card, the 26pt icon block, `title`, `badge`, `subtitle`, and trailing `⚙️ 📌` buttons.
> - `purahCreateSteppedRowAccessoryWithContext` supplies only a compact inline action button (`<= 22pt` tall) placed to the left of `⚙️ 📌`.
> - `purahCreateSteppedDrawerContentWithContext` is **only** rendered when the user stretches the chip tall (`bodyHeight >= 48.0pt`). **Never repeat the chip's icon, title, or badge inside the body view.**
> - `purahCreateOverviewDrawerContentWithContext` (`+N more` merged overview) must exclude `context.visibleSubItemIds` and **never draw a second header**.

#### 3. Decomposed Policy (`PurahExternalDecomposedPolicy` -> `purahDecomposedPolicyJSON`)
```swift
PurahExternalDecomposedPolicy(
    maxRailItems: 3,                   // Max visible chips before overflow
    minChipHeight: 56.0,               // Tactile metrics >= 56pt; Calendar >= 40pt; Todo >= 32pt
    maxChipHeight: 185.0,
    spacing: 2.5,
    overflowStrategy: "smartFold"      // "smartFold" (recommended) | "truncate" | "compactScale"
).toCString()
```

### 4.3 Host Bridge (`PurahHostBridge.shared`) & Calling AI (`askAI`)

`PurahExternalPluginSDK.swift` exports `purahSetHostActionBridge` automatically. Call `PurahHostBridge.shared`:
- `expand(pluginId:)` / `dismiss(pluginId:)` / `togglePin(pluginId:)`
- `showToast(pluginId:message:)` / `showWarning(pluginId:message:)`
- `openSettings(pluginId:)` / `requestLayoutRecalculation(pluginId:)`
- `performHaptic(pluginId:type:)` (`"alignment"` or `"levelChange"`)
- `setDecomposed(pluginId:_:)` (toggles and persists composite vs stepped mode)
- `askAI(pluginId:requestId:prompt:system:privacy:)` (`privacy`: `"remote"` or `"localOnly"`)

**Calling AI Rules**:
1. Declare `"usesAI": true` in `purahPluginManifestJSON` (otherwise the host replies with an error and never hits the provider).
2. Export `@_cdecl("purahHandleAIResponse")` receiving `(requestIdPtr, answerPtr, errorPtr)`. Exactly one of `answerPtr` or `errorPtr` is non-nil; copy C-strings immediately via `String(cString:)`.
3. `"localOnly"` is a strict promise: only `.appleIntelligence` qualifies as local; if the user's active provider is remote or a CLI agent, the host **refuses** the request instead of silently downgrading. `<think>` reasoning tags are stripped automatically.
4. Never call `askAI` inside SwiftUI `body`; trigger it only from explicit user actions.

### 4.4 Declarative Drawer Headers & 3-Layer Settings

#### Declarative Header Chrome (`purahHeaderAccessoryJSON`, `purahHeaderTrailingItemsJSON`, `purahOnHeaderAction`)
```
[Icon] Title  [HeaderAccessory]          [HeaderTrailingItems...] | [⚙️] [📌]
```
- **Left Accessory**: `PurahExternalHeaderAccessory.badge("3 ZEN", colorHex: "#FF6B6B")` or `.menu(text:systemIcon:options:)`.
- **Right Trailing Tools**: `PurahExternalHeaderTrailingItem.button(id:systemIcon:help:colorHex:)` or `.menu(id:systemIcon:help:options:)`.
- Clicks invoke `@_cdecl("purahOnHeaderAction")` with `(contextJSON, actionIdPtr)`.

#### 3-Layer Plugin Settings Architecture
1. **Layer 1 (Host-Provided Chrome)**: Plugin identity card (icon, version, description, Enable switch), Display Mode card (Composite vs Stepped when `purahSteppedItemsJSON` is exported), and Appearance card (`PurahColorPickerField` + Reset). **Never duplicate these controls inside your plugin settings!**
2. **Layer 2 (Declarative Schema — Recommended)**: Export `purahSettingsSchemaJSON` (`[PurahExternalSettingSection]` with `.toggle`, `.segmented`, `.pills`, `.slider`, `.stepper`, `.button`, `.info`) and `purahOnSettingChanged(contextJSON, key, value)`.
3. **Layer 3 (Custom SDK Controls)**: Export `purahCreateSettingsViewWithContext` using `PurahExternalSettingsCard`, `PurahExternalSettingToggleRow`, `PurahExternalSettingPillPickerRow`, `PurahExternalSettingSliderRow`, `PurahExternalSettingStepperRow`, and `PurahExternalSettingActionRow`.

### 4.5 Permissions & Code Signing
- **TCC Permissions**: macOS attributes every TCC prompt to the host bundle (`com.rheatin.purah`). External `.dylib` plugins declare required capabilities in `"permissions"` and read `context.grantedPermissions` at runtime; the user grants them in Purah Settings → System → Permissions.
- **Code Signing & Library Validation**: Purah enables `com.apple.security.cs.disable-library-validation` in `Purah.entitlements` so `Dev: Load Package...` can load locally compiled `.dylib`s without matching Team IDs, while `SecStaticCodeCheckValidity` still checks binary seal integrity (standard `swift build -c release` on Apple Silicon macOS already produces a valid ad-hoc signature).

---

## 5. Complete Compilable External Plugin Example (`Examples/PurahExamplePlugin`)

This example mirrors `Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift` and showcases **`PurahExternalElevatedCard`**, **`PurahExternalRecessedField`**, **`PurahExternalTactileButton`**, **live `purahUpdateContext` reactivity**, declarative rail gauges/headers, and stepped chips:

```swift
// Sources/<YourPluginTarget>/PurahExamplePlugin.swift
import SwiftUI
import AppKit
import Observation

// MARK: - 1. Live View Session (purahUpdateContext -> @Observable)
@MainActor
@Observable
final class ZenViewSession {
    var context: PurahExternalContext?

    init(context: PurahExternalContext? = nil) {
        self.context = context
    }

    private static let sessions = NSMapTable<NSView, ZenViewSession>.weakToStrongObjects()

    static func retain<V: View>(
        context: PurahExternalContext? = nil,
        @ViewBuilder makeView: (ZenViewSession) -> V
    ) -> UnsafeMutableRawPointer {
        let session = ZenViewSession(context: context)
        let pointer = PurahViewHost.retain(makeView(session))
        let view = Unmanaged<NSView>.fromOpaque(pointer).takeUnretainedValue()
        sessions.setObject(session, forKey: view)
        return pointer
    }

    static func update(viewPtr: UnsafeMutableRawPointer, context: PurahExternalContext) {
        let view = Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()
        sessions.object(forKey: view)?.context = context
    }
}

// MARK: - 2. Data Models & Namespaced Persistent State
struct ZenSession: Identifiable, Sendable {
    let id: String
    let title: String
    let minutes: Int
}

@MainActor
@Observable
final class ZenCounterState {
    static let shared = ZenCounterState()

    var count: Int = 0
    var targetGoal: Int = 10 {
        didSet { UserDefaults.standard.set(targetGoal, forKey: "purah.plugin.com.example.focus.targetGoal") }
    }
    var stepSize: Int = 1 {
        didSet { UserDefaults.standard.set(stepSize, forKey: "purah.plugin.com.example.focus.stepSize") }
    }
    var focusIntention: String = "" {
        didSet { UserDefaults.standard.set(focusIntention, forKey: "purah.plugin.com.example.focus.focusIntention") }
    }
    var pollTickCount: Int = 0
    var activeSessionTitle: String?

    init() {
        self.count = UserDefaults.standard.integer(forKey: "purah.plugin.com.example.focus.currentCount")
        let savedGoal = UserDefaults.standard.integer(forKey: "purah.plugin.com.example.focus.targetGoal")
        self.targetGoal = savedGoal > 0 ? savedGoal : 10
        let savedStep = UserDefaults.standard.integer(forKey: "purah.plugin.com.example.focus.stepSize")
        self.stepSize = savedStep > 0 ? savedStep : 1
        self.focusIntention = UserDefaults.standard.string(forKey: "purah.plugin.com.example.focus.focusIntention") ?? ""
    }

    func increment() {
        count += stepSize
        UserDefaults.standard.set(count, forKey: "purah.plugin.com.example.focus.currentCount")
    }

    func decrement() {
        count = max(count - stepSize, 0)
        UserDefaults.standard.set(count, forKey: "purah.plugin.com.example.focus.currentCount")
    }

    func reset() {
        count = 0
        UserDefaults.standard.set(count, forKey: "purah.plugin.com.example.focus.currentCount")
    }

    func notePollTick() { pollTickCount += 1 }
    func startSession(_ session: ZenSession) { activeSessionTitle = session.title }
}

// MARK: - 3. Composite Drawer Content View (Zero Theme Branches, Adapts to All Built-in & Market Themes)
struct ZenDrawerView: View {
    @Bindable private var state = ZenCounterState.shared
    let session: ZenViewSession
    @FocusState private var isIntentionFocused: Bool

    private var theme: PurahExternalThemeTokens? { session.context?.theme }
    private var primaryInk: Color { theme?.primaryInk ?? .primary }
    private var secondaryInk: Color { theme?.secondaryInk ?? .secondary }
    private var fontDesign: Font.Design { theme?.fontDesign ?? .rounded }
    private var accentColor: Color {
        if let hex = session.context?.accentColorHex { return Color(hex: hex) }
        return theme?.primaryAccent ?? Color(hex: "#FF6B6B")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PurahExternalElevatedCard(context: session.context) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(accentColor.opacity(0.16))
                            .frame(width: 40, height: 40)
                        Image(systemName: "flame.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("\(state.count)")
                                .font(.system(size: 28, weight: .heavy, design: fontDesign))
                                .foregroundColor(primaryInk)
                            Text("/ \(state.targetGoal)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(secondaryInk)
                        }
                        Text(state.activeSessionTitle.map { "Active: \($0)" } ?? "Completed Focus Cycles")
                            .font(.system(size: 10, weight: .medium, design: fontDesign))
                            .foregroundColor(secondaryInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }

            PurahExternalRecessedField(context: session.context, isFocused: isIntentionFocused) {
                HStack(spacing: 6) {
                    Image(systemName: "scope")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(isIntentionFocused ? accentColor : secondaryInk)
                    TextField("Current focus intention...", text: $state.focusIntention)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: fontDesign))
                        .foregroundColor(primaryInk)
                        .focused($isIntentionFocused)
                }
            }

            HStack(spacing: 8) {
                PurahExternalTactileButton(context: session.context) {
                    PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
                    state.decrement()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "minus").font(.system(size: 9, weight: .bold))
                        Text("Minus").font(.system(size: 10.5, weight: .semibold, design: fontDesign))
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(secondaryInk)
                }

                PurahExternalTactileButton(context: session.context) {
                    PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
                    state.increment()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        Text("Add +\(state.stepSize)").font(.system(size: 10.5, weight: .bold, design: fontDesign))
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(accentColor)
                }

                PurahExternalTactileButton(context: session.context) {
                    PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "levelChange")
                    state.reset()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(secondaryInk)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - 4. C-ABI Exports (Full Reference in Examples/PurahExamplePlugin)
private let manifestJSON = """
{
    "id": "com.example.focus",
    "displayName": "Zen Counter",
    "systemIcon": "flame.fill",
    "author": "Purah Community",
    "version": "1.0.0",
    "description": "Dynamic SPM example plugin: ambient habit counter & focus tracking",
    "defaultEdge": "right",
    "preferredZone": "goldenAction",
    "ergonomicWeight": 30.0,
    "minLengthRatio": 0.15,
    "defaultColorHex": "#FF6B6B",
    "defaultDrawerWidth": 290.0,
    "category": "Lightweight",
    "permissions": [],
    "tags": ["Focus", "Counter", "Ambient"],
    "isCommunity": true,
    "minimumDrawerHeight": 140.0,
    "preferredDrawerHeight": 320.0,
    "defaultDecomposed": false,
    "pollingInterval": 5.0
}
"""

@_cdecl("purahPluginABIVersion")
public func purahPluginABIVersion() -> UnsafePointer<CChar> {
    return PurahCStringPool.internStatic("1")
}

@_cdecl("purahPluginManifestJSON")
public func purahPluginManifestJSON() -> UnsafePointer<CChar> {
    return PurahCStringPool.internStatic(manifestJSON)
}

@MainActor
@_cdecl("purahRailBarStateJSON")
public func purahRailBarStateJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)
    let state = ZenCounterState.shared
    let ratio = Double(state.count) / Double(max(state.targetGoal, 1))
    return PurahExternalRailBarState(
        style: "gauge",
        ratio: min(max(ratio, 0.0), 1.0),
        minimumVisibleFill: 4.0,
        accessibilityValueLabel: "\(state.count) of \(state.targetGoal) cycles"
    ).toCString()
}

@MainActor
@_cdecl("purahCreateDrawerViewWithContext")
public func purahCreateDrawerViewWithContext(contextJSON: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
    let context = PurahExternalContext.decode(from: contextJSON)
    return ZenViewSession.retain(context: context) { session in
        ZenDrawerView(session: session)
    }
}

@MainActor
@_cdecl("purahUpdateContext")
public func purahUpdateContext(viewPtr: UnsafeMutableRawPointer, contextJSON: UnsafePointer<CChar>) {
    guard let context = PurahExternalContext.decode(from: contextJSON) else { return }
    ZenViewSession.update(viewPtr: viewPtr, context: context)
}
```
> See `Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift` for the full file including `purahCreateSettingsViewWithContext`, `purahHeaderAccessoryJSON`, `purahHeaderTrailingItemsJSON`, `purahOnHeaderAction`, `purahSteppedItemsJSON`, `purahDecomposedPolicyJSON`, `purahCreateSteppedRowAccessoryWithContext`, `purahCreateSteppedDrawerContentWithContext`, `purahCreateOverviewDrawerContentWithContext`, `purahDynamicBarColorHex`, `purahDynamicAccentColorHex`, `purahOnPollingTick`, and `purahOnRailBarTapWithContext`.

---

## 6. Local Development & Hot Reload Workflow

1. Create a standalone directory with `Package.swift` (`.library(..., type: .dynamic, ...)`), copy `PurahExternalPluginSDK.swift` verbatim, and write your plugin source.
2. Open Purah Preferences (`Cmd + ,`) → **Market (Plugins)** → click **`Dev: Load Package...`** and select the folder containing `Package.swift` or a prebuilt `.dylib`.
3. Purah runs `swift build -c release` in the background, verifies the code signature and ABI version, and mounts your pod onto the edge rail.
4. After editing source files, click **`Rebuild`** in the Marketplace header. *(Note: if the exact `.dylib` path is already mapped in the current process, macOS `dlopen` returns the resident image; relaunch Purah when prompted to load the newly compiled binary.)*

---

## 7. Track B: Built-in Host Plugin Reference (`PurahPodPlugin` — Purah Repo Only)

> ⚠️ **For contributors working inside the Purah repository only.** Standalone packages must use Track A (Sections 0–6).

Built-in plugins conform to `PurahPodPlugin` (`Sources/PurahUI/Plugins/PurahPodPlugin.swift`), describe the 8pt rail bar via `PurahRailBarDescriptor` (`.solid`, `.gauge`, `.audioWave`), declare `settingsSections(store:)` / `headerAccessory(context:)` / `headerTrailingItems(context:)`, and consume:
- `PurahPluginContext` (`edge`, `railWidth`, `slotHeight`, `drawerWidth`, `isExpanded`, `isPinned`, `accentColor`, `palette`, `visibleSubItemIds`, `requestExpand(_:)`, `requestDismiss(_:)`, `togglePin(_:)`, `acknowledgeAlert(id:)`, `requestLayoutRecalculation()`, `openSettings()`, `showToast(_:_:)`, `showWarning(_:)`, `performHaptic(_:)`, `playSound(_:)`, `requestCapability(_:)`).
- `ScopedPluginStorage` + `PurahPluginFileStorage` + `PurahDiskRepository<Item>` (**Star Protection Immunity Rule**: items with `isFavorite == true` are immune to retention expiration and disk quota pruning).
- Pod Presentation Kit: `PurahAdaptiveTierDrawer` (8pt hysteresis), `PurahScrollableBody`, `PurahOverviewList(showsHeader: false)`, `PurahDeclarativeSettingsView`, `PurahSettingsControls`, and `PurahAIService.ask(_:system:privacy:)`.

---

## 8. Agent Pre-Delivery Self-Verification Checklist & Shell Commands (14-Item Gate)

Before delivering a standalone external plugin, an autonomous agent **MUST** run the following verification commands from the plugin's package root and confirm all 14 checklist items:

### 8.1 Mandatory Verification Shell Commands

```bash
# 1. Release build with zero errors and zero warnings
swift build -c release --disable-sandbox

# 2. Verify exported C-ABI symbols in the compiled dylib
nm -gU .build/release/lib*.dylib | grep _purah

# 3. Anti-pattern hygiene scan (must return 0 forbidden matches)
grep -rnE "\.(ultraThinMaterial|regularMaterial|thinMaterial|thickMaterial|glassEffect)" Sources/ && echo "FAIL: Forbidden system material found" || echo "PASS: Material hygiene clean"
grep -rnE "PurahExternalElevatedCard|PurahExternalRecessedField|PurahExternalTactileButton" Sources/ | head -n 5

# 4. Verify Mach-O code signature integrity
codesign -dv --verbose=2 .build/release/lib*.dylib
```

### 8.2 14-Item Pre-Delivery Checklist

1. **[ ] Verbatim SDK Copy**: `PurahExternalPluginSDK.swift` was copied unchanged from `Purah.app` or the official repo into `Sources/<Target>/PurahExternalPluginSDK.swift`.
2. **[ ] Valid Dynamic `Package.swift`**: Declares `.library(name: "<Target>", type: .dynamic, targets: ["<Target>"])`, `platforms: [.macOS(.v14)]`, and `dependencies: []`.
3. **[ ] Clean Release Build**: `swift build -c release` completes with exit code `0`, zero errors, and zero Swift 6 concurrency/deprecation warnings.
4. **[ ] Required C-ABI Exports Present**: `nm -gU` confirms `_purahPluginManifestJSON`, `_purahPluginABIVersion` (`"1"`), `_purahCreateDrawerViewWithContext`, `_purahUpdateContext`, and `_purahSetHostActionBridge` are exported (`T`).
5. **[ ] Valid Manifest & Unique ID**: `id` matches `^[A-Za-z0-9._-]{1,64}$` (no leading `.`, no `..`/`/`, no collision with built-in IDs); `defaultEdge`, `preferredZone`, `category`, `permissions`, and `alertStyle` match the exact schema strings in Section 2.
6. **[ ] Valid Composite Height Bounds**: `minimumDrawerHeight >= 120.0` AND `preferredDrawerHeight >= minimumDrawerHeight + 24.0` (never set equal!).
7. **[ ] Non-Clipping at Minimum Height**: Drawer body renders cleanly at `minimumDrawerHeight` with no clipped buttons or overlapping text (return a plain `VStack` for host-managed scrolling on simple lists/`+N more` overviews, or use `ScrollView(.vertical)` when pinning headers/footers).
8. **[ ] Clean Host Chrome Boundaries**: No custom 8pt rail bar view, no custom card backdrop, no duplicate drawer title bar, and no custom Pin/Gear buttons; header extensions use `purahHeaderAccessoryJSON` / `purahHeaderTrailingItemsJSON`.
9. **[ ] Zero Forbidden Materials**: Zero occurrences of `.ultraThinMaterial`, `.regularMaterial`, `.thinMaterial`, `.thickMaterial`, or `.glassEffect`; all cards, inputs, and buttons use `PurahExternalElevatedCard`, `PurahExternalRecessedField`, and `PurahExternalTactileButton`.
10. **[ ] Zero Theme Branches & Live `purahUpdateContext`**: Uses an `@Observable` `PluginViewSession` + `NSMapTable.weakToStrongObjects()` updated in `purahUpdateContext` with zero `if themeId == ...` branches, re-rendering live on theme switches.
11. **[ ] Stepped & Overview Compliance (if stepped)**: Follows Default Composite Principle (`defaultDecomposed` omitted/`false` unless intended); `purahCreateSteppedDrawerContentWithContext` never repeats chip icon/title/badge; `purahCreateOverviewDrawerContentWithContext` excludes `context.visibleSubItemIds` and draws no second header.
12. **[ ] Declared Permissions & AI Usage**: Any checked `grantedPermissions` capability is declared in `permissions`; any `askAI` call has `"usesAI": true` in the manifest and exports `purahHandleAIResponse`.
13. **[ ] C-String & ARC Pointer Safety**: Static C-strings use `PurahCStringPool.internStatic(...)` and dynamic payloads use `.toCString()` / `.encodeListToCString(...)` (`PurahCStringPool.publishTransient`, never dangling `withCString` pointers); `purahUpdateContext` uses `takeUnretainedValue()`.
14. **[ ] Scoped Persistence & Host Polling**: All `UserDefaults` keys are prefixed with `purah.plugin.<pluginId>.` (files under `context.storageDirectoryPath`); periodic work uses manifest `pollingInterval` + `purahOnPollingTick` with zero private `Timer`s.
