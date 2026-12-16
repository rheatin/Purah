# Project Purah Plugin Development Guide

Build edge rail widgets and drawer cards for Project Purah without modifying the host layout engine or cloning the Purah repository. Purah supports three plugin tracks so you can pick the smallest runtime that fits your plugin's requirements.

---

## 0. Track selection and agent quick-bootstrap

Choose the right track before writing code. Use Track 1 by default unless your plugin needs direct macOS system APIs, custom AppKit or Metal rendering, or animations faster than 10 Hz.

### Track selection matrix

| Dimension | Track 1: JavaScript Lightweight Plugin (Default, 80 to 90% of marketplace plugins) | Track 2: Native Swift C-ABI Plugin (Heavy system and custom rendering) | Track 3: Built-in Host Plugin (Core maintainers only) |
| :--- | :--- | :--- | :--- |
| **Package format** | Folder with `manifest.json` and `main.js` (or `index.js` or custom relative `entry`) | Standalone Swift 6 Package (`Package.swift` `.dynamic` library) or `.dylib` with verbatim `PurahExternalPluginSDK.swift` | Swift source inside `Sources/PurahUI/Plugins/BuiltIn/` |
| **Responsibilities and best fit** | Local stateful utilities, hydration and habit trackers, Pomodoro and focus timers, daily metric panels, lightweight checklists, local calculators, reference cards | Networked plugins (GitHub PR/CI, weather, exchange rates, service checks), host AI (`askAI`), URL/app launchers, terminal emulators (PTY), CoreAudio visualizers, SMC/IOKit telemetry, system drag-and-drop, rich text/Markdown editors, custom Metal/Canvas rendering | Official core pods bundled inside `Purah.app` |
| **Not suited for** | Synchronous offline v1 sandbox: no `fetch`/`http` networking, no `openURL`/shell execution, no `askAI`, no inline text-input node, and no direct macOS frameworks or continuous animations above 10 Hz | Local stateful counters, timers, and dashboards where zero-build hot reload is faster | Any third-party or standalone repository |
| **Compilation** | None. No Xcode or Swift toolchain required. | `swift build -c release` (or JIT build via **Dev: Load Package...**) | Full Purah host build (`./build.sh` or `swift build`) |
| **Install, reload, and unload** | Instant hot-install, zero-restart **Reload**, and instant hot-uninstall. Each plugin runs in an isolated `JavaScriptCore` `JSVirtualMachine` and `JSContext`. | Fresh installs hot-load via `dlopen`. Updating a `.dylib` already loaded in the same process uses one-click **Restart & Load**. | Requires rebuilding and relaunching `Purah.app` |
| **Crash isolation** | Uncaught JavaScript exceptions are captured by `JSContext.exceptionHandler` and render an in-drawer error card with a **Retry** button without crashing Purah. | Native in-process code; invalid pointers or uncaught traps crash the host. | Native in-process host code |
| **Theme rendering** | 100% native SwiftUI via `PurahDeclarativeNode` and `PurahSurfaceTokens`. Automatically adapts to every built-in, Purah-Market, and `.purahtheme` pack with no CSS or theme code. | Opt-in via `PurahExternalElevatedCard`, `PurahExternalRecessedField`, `PurahExternalTactileButton`, `context.theme`, and live `purahUpdateContext`. | Direct access to `PurahSurfaceTokens`, `ThemeManager`, and internal UI kits |
| **Reference example** | `Examples/PurahExampleJSPlugin/` | `Examples/PurahExamplePlugin/` | `Sources/PurahUI/Plugins/BuiltIn/` |

### Track 1 quick-bootstrap (JavaScript lightweight plugin)

1. Create a folder containing `manifest.json` and `main.js`. Do not place a `Package.swift` file in that folder.
2. Export `renderDrawer(ctx)` (and optional hooks such as `railBarState`, `onAction`, `steppedItems`, and `settingsSchema`) via `module.exports`, `globalThis.purahPlugin`, or top-level functions.
3. Open Purah Preferences (`Cmd + ,`), open **Market (Plugins)**, click **Dev: Load Package...**, and select the folder.
4. Edit `main.js` and click **Reload** on the plugin card to apply changes with zero restart. See Section 3 for the complete Track 1 contract.

### Track 2 quick-bootstrap (Native Swift C-ABI plugin)

If your plugin requires native Swift 6, SwiftUI, AppKit, Metal, or macOS system frameworks from a standalone repository:

#### Step 1: Copy `PurahExternalPluginSDK.swift` verbatim

Locate the single-file external SDK in this priority order:
1. Standard macOS installation path:
   `/Applications/Purah.app/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift`
2. Spotlight fallback if `Purah.app` is installed elsewhere:
   ```bash
   APP_PATH=$(mdfind "kMDItemCFBundleIdentifier == 'com.rheatin.purah'" | head -n 1)
   cp -p "$APP_PATH/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift" Sources/<YourPluginTarget>/
   # Also bundled inside the PurahUI resource bundle:
   # "$APP_PATH/Contents/Resources/Purah_PurahUI.bundle/Contents/Resources/Resources/PurahExternalPluginSDK.swift"
   ```
3. Inside the Purah repository:
   `Sources/PurahUI/Resources/PurahExternalPluginSDK.swift`

> **Mandatory rule**: Copy `PurahExternalPluginSDK.swift` unchanged into `Sources/<YourPluginTarget>/PurahExternalPluginSDK.swift`. Do not modify, trim, or redeclare SDK types, bridge callbacks, or surface primitives.

#### Step 2: Configure a zero-dependency `Package.swift`

External native plugins compile as a Swift 6 `.dynamic` library linking only Apple system frameworks (`SwiftUI`, `AppKit`, `Foundation`, `Observation`):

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
            dependencies: [] // Never depend on PurahCore or PurahUI
        )
    ]
)
```

Never `import PurahCore` or `import PurahUI` from a standalone package. Those modules are reserved for Track 3 built-in pods inside `Sources/PurahUI/Plugins/BuiltIn/`.

---

## 1. Architecture overview and core design principles

Purah consists of three decoupled modules:
- **`PurahCore`**: Data models (`PurahPluginManifest`, `PurahDeclarativeNode`), ergonomic auto-layout (`PurahWorkspaceStore.resolvedPhysicalLayout` and `SpringConstraintSolver`), system services, and isolated storage (`ScopedPluginStorage`).
- **`PurahUI`**: SwiftUI view hierarchy, plugin protocol (`PurahPodPlugin`), runtime context (`PurahPluginContext`), theme engine (`PurahThemePack` and `PurahSurfaceTokens`), JavaScript runtime (`JSPluginSandbox`, `JSPluginLoader`, `JSBackedPodPlugin`, `PurahDeclarativeViewRenderer`), and native dynamic loader (`PluginDynamicLoader`).
- **`PurahApp`**: AppKit window lifecycle (`AmbientRailWindow`), edge monitor (`EdgeMouseMonitor`), and multi-screen coordinator.

### Core design principles

1. **Swift 6 concurrency safety (Track 2 and Track 3)**: Annotate UI and state types with `@MainActor`, and conform cross-task payloads to `Sendable`.
2. **Host-owned rail and chrome rule**:
   - **Never draw custom 8pt edge rail bars**: The host (`PurahUI`) renders every 8pt edge rail bar in both composite and stepped modes. Describe rail state through data models (`railBarState` and `steppedItems` in Track 1, `purahRailBarStateJSON` and `purahSteppedItemsJSON` in Track 2, or `PurahRailBarDescriptor` in Track 3).
   - **Never draw card backgrounds, headers, or pin and gear buttons**: The host draws `.liquidDrawerBackground`, the edge-flush card shape, the header row, the icon block, and trailing gear and pin buttons (`PurahDrawerHeaderTools`). Plugins supply body content and optional declarative header descriptors (`headerAccessory` and `headerTrailingItems`).
   - **Never bypass the tactile theme engine**: Track 1 plugins emit `PurahDeclarativeNode` JSON rendered natively through `PurahSurfaceTokens`. Track 2 plugins never use `.ultraThinMaterial`, `.regularMaterial`, `.thinMaterial`, `.thickMaterial`, `.glassEffect`, or custom outer shadows; instead they use `PurahExternalElevatedCard`, `PurahExternalRecessedField`, and `PurahExternalTactileButton`.
3. **Host geometry clamping and non-clipping invariant**:
   - The host clamps `minimumDrawerHeight` to at least `120.0` pt. Set `preferredDrawerHeight` strictly greater than `minimumDrawerHeight` (the host enforces at least `+24.0` pt).
   - External views are clipped and clamped to `slotHeight` minus header and padding. Content must render cleanly at `minimumDrawerHeight` without clipped buttons or overlapping text. For Track 2 lists and `+N more` overviews, return a plain `VStack` so `PurahClampedPluginContainerView` handles scrolling automatically, or use `ScrollView(.vertical)` when pinning headers or footers.
4. **Physical co-planar height rule**: When a single-card drawer slides out from the edge, its height matches its rail bar (`drawerHeight == barHeight`).
5. **Default composite principle**: Start plugins in composite mode by omitting `defaultDecomposed` or setting it to `false`, unless multi-chip stepped display is the primary layout. User toggles in the Live Rail Sculptor (`⌃⌥E`) or Settings persist in the host and always override the manifest default.
6. **Namespaced storage and disk persistence rule**: Track 1 plugins read and write through `purah.storage`, which writes to `ScopedPluginStorage` under `purah.plugin.<pluginId>.<key>`. Track 2 plugins must prefix every `UserDefaults` key with `purah.plugin.<pluginId>.` and write large files or caches under `context.storageDirectoryPath` (`~/Library/Application Support/Purah/Plugins/<pluginId>/`).

---

## 2. Plugin metadata manifest (`PurahPluginManifest`)

Every plugin provides a static manifest:
- Track 1 (JavaScript): a `manifest.json` file at the root of the plugin folder.
- Track 2 (Native Swift C-ABI): a UTF-8 JSON C-string returned by `@_cdecl("purahPluginManifestJSON")`.
- Track 3 (Built-in): `nonisolated var manifest: PurahPluginManifest`.

```swift
public struct PurahPluginManifest: Identifiable, Codable, Sendable, Equatable {
    public let id: String                        // Unique ID (1..64 chars: A-Z a-z 0-9 . _ -, no leading dot, no '..' or '/')
    public var displayName: String               // Display name in UI
    public var systemIcon: String                // SF Symbols icon name, e.g. "drop.fill"
    public var author: String                    // Author or organization name
    public var version: String                   // Semantic version string, e.g. "1.0.0"
    public var description: String               // Concise plugin description
    public var defaultEdge: MountEdge            // Default screen edge: "left" or "right"
    public var preferredZone: ZoneType           // Ergonomic zone: "glance", "goldenAction", or "quickFlick"
    public var ergonomicWeight: Double           // Elastic layout weight, typically 20.0..50.0
    public var minLengthRatio: Double            // Minimum height ratio along screen height, e.g. 0.15
    public var defaultColorHex: String           // Brand accent color hex, e.g. "#0A84FF"
    public var defaultDrawerWidth: Double        // Expanded drawer width (260..320pt for standard cards, up to 520pt for wide tools)
    public var category: PluginFootprintCategory // "Lightweight" | "System Service" | "Heavy / Metal GPU"
    public var permissions: [PluginPermission]   // Required system permissions
    public var website: String?                  // Optional homepage URL
    public var tags: [String]                    // Search and category tags
    public var isCommunity: Bool                 // Set to true for third-party/community plugins
    public var downloadUrl: String?              // Optional download URL
    public var minimumDrawerHeight: Double?      // Composite drawer minimum height (clamped to >= 120.0pt)
    public var preferredDrawerHeight: Double?    // Composite drawer preferred height (must be > minimumDrawerHeight; host enforces >= +24.0pt)
    public var defaultDecomposed: Bool?          // Start in Stepped Chips mode by default (requires steppedItems / purahSteppedItemsJSON)
    public var pollingInterval: Double?          // Host-managed polling interval in seconds (requires onPollingTick / purahOnPollingTick)
    public var usesAI: Bool                      // Allow PurahHostBridge.shared.askAI (default false)
    public var supportsAlerts: Bool              // Register in per-pod Alert Settings (default false)
    public var alertStyle: PluginAlertStyle?     // Default edge alert style: "breathingBeacon" | "sonarWave" | "subtleGlow"
    public var entry: String?                    // Optional relative JS entry script path for Track 1 (e.g. "main.js")
}
```

### Manifest JSON quick reference

| JSON field | Type | Valid values and constraints |
| :--- | :--- | :--- |
| `id` | `String` (**Required**) | `1...64` chars (`A-Za-z0-9._-`), no leading `.`, no `..` or `/`, must not collide with built-in IDs (`vitals`, `scripts`, `terminal`, `notes`, `shelf`, `music`, `calendar`, `todo`, `clipboard`, `ai`) |
| `displayName` | `String` (**Required**) | Human-readable display title |
| `systemIcon` | `String` (**Required**) | Valid SF Symbols name |
| `author` | `String` (**Required**) | Author or organization |
| `version` | `String` (**Required**) | Semantic version string (for example `"1.0.0"`) |
| `description` | `String` (**Required**) | Short description shown in Marketplace and Settings |
| `defaultEdge` | `String` (**Required**) | `"left"` \| `"right"` |
| `preferredZone` | `String` (**Required**) | `"glance"` \| `"goldenAction"` \| `"quickFlick"` |
| `ergonomicWeight` | `Double` (**Required**) | Recommended `20.0 ... 50.0` |
| `minLengthRatio` | `Double` (**Required**) | Recommended `0.10 ... 0.25` |
| `defaultColorHex` | `String` (**Required**) | `"#RRGGBB"` |
| `defaultDrawerWidth` | `Double` (Optional, default `260.0`) | Recommended `260.0 ... 520.0` |
| `category` | `String` (Optional, default `"Lightweight"`) | `"Lightweight"` \| `"System Service"` \| `"Heavy / Metal GPU"` |
| `permissions` | `[String]` (Optional, default `[]`) | `"Calendar"`, `"Reminders"`, `"Microphone"`, `"Apple Music"`, `"Shell Execution"`, `"Mach Telemetry"`, `"File System"`, `"Clipboard"` (unknown future names land in `unsupportedPermissions` without failing manifest load) |
| `tags` | `[String]` (Optional, default `[]`) | Search and category tags (for example `["Habit", "JavaScript"]`) |
| `isCommunity` | `Bool` (Optional, default `false`) | Set to `true` for third-party or community plugins |
| `website` | `String?` (Optional) | Optional homepage or documentation URL |
| `downloadUrl` | `String?` (Optional) | Optional release download URL |
| `minimumDrawerHeight` | `Double?` (Optional, default `120.0`) | Must be `>= 120.0` (values below 120 are clamped up to `120.0`) |
| `preferredDrawerHeight` | `Double?` (Optional, default `max(min * 1.5, min + 24.0)`) | Must be strictly `> minimumDrawerHeight` (recommended `>= minimumDrawerHeight + 60`; host enforces `>= +24.0`) |
| `defaultDecomposed` | `Bool?` (Optional) | `true` \| `false` (omitted behaves as `false`) |
| `pollingInterval` | `Double?` (Optional) | Host-managed timer interval in seconds (requires `onPollingTick` in Track 1 or `purahOnPollingTick` in Track 2). Values below `1.0` are clamped to `1.0` |
| `usesAI` | `Bool` (Optional, default `false`) | Must be `true` to invoke `PurahHostBridge.shared.askAI` (Track 2) |
| `supportsAlerts` | `Bool` (Optional, default `false`) | Registers the pod in per-pod Alert Settings |
| `alertStyle` | `String?` (Optional) | `"breathingBeacon"` \| `"sonarWave"` \| `"subtleGlow"` |
| `entry` | `String?` (Optional, Track 1 only) | Relative script path inside the plugin folder (for example `"main.js"` or `"src/index.js"`). If omitted, `JSPluginLoader` checks `main.js` then `index.js`. Absolute paths, `..`, `\`, `~`, and symlinks pointing outside the plugin folder are rejected. |

---

## 3. Track 1: JavaScript lightweight plugin development

Track 1 plugins run inside `JSPluginSandbox` on Apple's built-in `JavaScriptCore` engine. Each plugin receives its own `JSVirtualMachine` and `JSContext`, so globals and heap memory never leak between plugins.

Instead of returning HTML or CSS, Track 1 hooks return plain JavaScript objects matching `PurahDeclarativeNode`. `JSBackedPodPlugin` passes those decoded trees to `PurahDeclarativeViewRenderer`, which renders native SwiftUI views through `PurahSurfaceTokens` and `ThemeManager.shared.palette`. Every built-in theme (`Liquid Native`, `Sheikah Slate`, `Daylight Paper`, `Tactile Studio`), every Purah-Market theme, and every user `.purahtheme` pack applies automatically with zero styling code in your script.

### 3.1 Folder structure

A Track 1 plugin is a plain folder with two files:

```text
MyHydrationPlugin/
├── manifest.json   # Required PurahPluginManifest JSON
└── main.js         # Entry script (or index.js, or relative path declared in manifest.entry)
```

`JSPluginLoader.isJSPluginDirectory(_:)` recognizes a folder as a Track 1 plugin when it contains `manifest.json` and does not contain `Package.swift`. `JSPluginLoader.validatePackage(at:)` enforces these boundary rules:
- `manifest.json` must decode as a valid `PurahPluginManifest`.
- `manifest.id` must pass `PurahPluginFileStorage.isValidPluginId(_:)` and must not collide with any built-in or already-loaded plugin ID.
- If `manifest.entry` is set, it must be a relative path inside the plugin directory without leading `/`, leading `~`, backslashes `\`, or `..` segments.
- Symlinks that resolve outside the plugin directory are rejected.

### 3.2 Minimal working example

See `Examples/PurahExampleJSPlugin/manifest.json` and `Examples/PurahExampleJSPlugin/main.js` for the complete runnable reference plugin (including stepped chips, row accessories, overview deduplication, header actions, and declarative settings).

Minimal `manifest.json`:

```json
{
  "id": "com.example.js.hydration",
  "displayName": "Hydration",
  "systemIcon": "drop.fill",
  "author": "Purah Community",
  "version": "1.0.0",
  "description": "Daily hydration gauge and quick cup counter",
  "defaultEdge": "right",
  "preferredZone": "glance",
  "ergonomicWeight": 28.0,
  "minLengthRatio": 0.14,
  "defaultColorHex": "#0A84FF",
  "defaultDrawerWidth": 290.0,
  "category": "Lightweight",
  "permissions": [],
  "tags": ["Hydration", "Habit", "JavaScript"],
  "isCommunity": true,
  "minimumDrawerHeight": 180.0,
  "preferredDrawerHeight": 260.0,
  "defaultDecomposed": false,
  "entry": "main.js"
}
```

Minimal `main.js`:

```javascript
function getCups() {
    var value = purah.storage.get("cups");
    return typeof value === "number" ? value : 0;
}

module.exports = {
    railBarState: function(ctx) {
        var cups = getCups();
        return {
            style: "gauge",
            ratio: Math.min(1.0, cups / 8.0),
            accessibilityValueLabel: cups + " of 8 cups"
        };
    },

    renderDrawer: function(ctx) {
        var cups = getCups();
        return {
            type: "vstack",
            spacing: 7,
            children: [
                {
                    type: "card",
                    children: [
                        {
                            type: "metricRing",
                            value: String(cups),
                            unit: "of 8",
                            progress: Math.min(1.0, cups / 8.0),
                            rightTitle: "Daily Hydration",
                            rightSubtitle: (cups * 250) + " ml logged",
                            tone: cups >= 8 ? "success" : "accent"
                        }
                    ]
                },
                {
                    type: "buttonRow",
                    items: [
                        { id: "add-cup", title: "+1 Cup", systemIcon: "drop.fill", style: "accent", help: "Log one cup" },
                        { id: "reset-day", title: "Reset", style: "ghost", help: "Reset count" }
                    ]
                }
            ]
        };
    },

    onAction: function(actionId, ctx) {
        if (actionId === "add-cup") {
            var next = getCups() + 1;
            purah.storage.set("cups", next);
            purah.haptic("alignment");
            purah.toast("Logged cup " + next);
            purah.refresh();
        } else if (actionId === "reset-day") {
            purah.storage.set("cups", 0);
            purah.haptic("levelChange");
            purah.refresh();
        }
    }
};
```

`JSPluginSandbox` resolves exported hooks in this order:
1. `module.exports.<hookName>` (recommended)
2. `globalThis.purahPlugin.<hookName>`
3. Top-level global `function <hookName>(...)`

### 3.3 `purah.*` host API reference

`JSPluginSandbox` injects the `purah` and `console` globals into every plugin's `JSContext`:

| Host API | Arguments | Return value | Behavior |
| :--- | :--- | :--- | :--- |
| `purah.storage.get(key)` | `key: string` | Parsed JSON value, raw `string`, or `null` | Reads from `ScopedPluginStorage` (`purah.plugin.<pluginId>.<key>`). Attempts `JSON.parse` and returns the raw string if parsing fails. |
| `purah.storage.set(key, value)` | `key: string`, `value: any` | `void` | Serializes `value` with `JSON.stringify` and saves it under `purah.plugin.<pluginId>.<key>`. Passing `null` or `undefined` removes the key. |
| `purah.storage.remove(key)` | `key: string` | `void` | Removes `key` from `ScopedPluginStorage`. |
| `purah.toast(message)` | `message: string` | `void` | Displays a host toast notification. |
| `purah.warning(message)` | `message: string` | `void` | Displays a host warning toast. |
| `purah.haptic(type)` | `type?: "alignment" \| "levelChange"` | `void` | Performs tactile feedback on the host (defaults to `"alignment"`). |
| `purah.refresh()` | None | `void` | Increments `JSBackedPodPlugin.renderRevision` and invalidates the workspace layout cache so drawers, headers, and rail bars re-render immediately. |
| `purah.openSettings()` | None | `void` | Opens this plugin's settings page in Purah Preferences. |
| `purah.dismiss()` | None | `void` | Dismisses the active drawer when the pod is not pinned. |
| `purah.log(message)` | `message: string` | `void` | Logs an info entry under category `JSPlugin.<pluginId>` via `DiagnosticLogger.shared`. |
| `console.log` / `warn` / `error` | `...args` | `void` | Formats arguments and forwards them to `DiagnosticLogger.shared` under `JSPlugin.<pluginId>`. |

**Track 1 JavaScript runtime guarantees and limits**:
- **Engine and single-file module rule**: Runs on Apple `JavaScriptCore` (ES6+/ES2020 syntax, `Date`, `JSON`, `Math`, `globalThis`, `module.exports`). CommonJS `require()` is **not** provided; keep plugin logic in the entry script or pre-bundle into `main.js`.
- **Synchronous offline sandbox**: All hooks run synchronously. Track 1 v1 provides no `fetch`/`XMLHttpRequest`, no `setTimeout`, no `openURL`, no `askAI`, and no async `Promise` hooks. Use Track 2 if your plugin needs networking or system frameworks.
- **State and storage lifecycle**: `purah.storage` is safe during top-level script evaluation and inside every hook, serializing any JSON-compatible value with `JSON.stringify`/`JSON.parse`. Top-level JS variables persist across hook calls within the same sandbox until **Reload** or unmount tears down the `JSContext`.

### 3.4 Exported hook functions reference

Every hook receives a plain JavaScript `ctx` object matching `PurahABIContextPayload` (extra parameters precede `ctx`). Common `ctx` fields and types:
- `pluginId: string`, `edge: "left" | "right"`, `railWidth: number`, `slotHeight: number`, `drawerWidth: number`
- `isExpanded: boolean`, `isPinned: boolean`, `isDark: boolean`, `isDecomposed: boolean`
- `accentColorHex: string`, `primaryAccentHex: string`, `borderColorHex: string`, `paletteStyle: string`
- `storageDirectoryPath: string`, `visibleSubItemIds: string[]` (currently visible stepped sub-item IDs, may be empty), `grantedPermissions: string[]`, `theme: object | null`

| Exported hook | Signature | Return type | Purpose and refresh behavior |
| :--- | :--- | :--- | :--- |
| `renderDrawer` | `(ctx)` | `PurahDeclarativeNode \| null` | Composite drawer body rendered natively by `PurahDeclarativeViewRenderer`, automatically wrapped in `PurahScrollableBody`. |
| `onAction` | `(actionId, ctx)` | `void` | Handles clicks from `button`, `buttonRow`, and clickable `progressRow` nodes across `renderDrawer`, `renderSteppedRowAccessory`, `renderSteppedBody`, and `renderOverview`. The host bumps `renderRevision` and invalidates layout afterward. |
| `railBarState` | `(ctx)` | `PurahABIRailBarState \| null` | Describes the 8pt composite rail bar (Section 3.5.1). Set `isAlerting: true` with `manifest.supportsAlerts: true` to trigger edge alerts. |
| `headerAccessory` | `(ctx)` | `PurahHeaderAccessoryDescriptor \| null` | Renders a badge or dropdown menu beside the drawer title (Section 3.5.2). Return `null` to hide. |
| `headerTrailingItems` | `(ctx)` | `PurahHeaderTrailingItem[]` | Adds trailing 20x20pt header buttons or menus to the left of gear and pin (Section 3.5.3). |
| `onHeaderAction` | `(actionId, ctx)` | `void` | Handles clicks on `headerTrailingItems` buttons and `menuOptions` items (receives that button's or option's `id`). Automatically refreshes UI afterward. |
| `steppedItems` | `(ctx)` | `PurahABISubItem[]` | Exporting this function enables stepped chips mode (Section 3.5.4). Setting a chip's `state` to `"alerting"` triggers edge alerts. |
| `decomposedPolicy` | `(ctx)` | `PurahABIDecomposedPolicy \| null` | Read once when the plugin loads to configure stepped layout rules (Section 3.5.5). |
| `renderSteppedRowAccessory` | `(subItemId, ctx)` | `PurahDeclarativeNode \| null` | Inline control to the left of gear and pin on a stepped chip row. Return `null` to omit for a given `subItemId`. |
| `renderSteppedBody` | `(subItemId, ctx)` | `PurahDeclarativeNode \| null` | Progressive-disclosure body rendered beneath a stepped chip when stretched to at least 48pt body height (wrapped in `PurahScrollableBody`). Return `null` to omit. Do not repeat the chip icon, title, or badge. |
| `renderOverview` | `(ctx)` | `PurahDeclarativeNode \| null` | Body for the `+N more` merged overview drawer (wrapped in `PurahScrollableBody`). Exclude every ID in `ctx.visibleSubItemIds` and draw no second header. |
| `settingsSchema` | `(ctx)` | `PurahPluginSettingSection[]` | Declares native Layer 2 settings cards supporting 7 control types (Section 3.5.6). |
| `onSettingChanged` | `(key, value, ctx)` | `void` | Invoked when a Layer 2 setting changes (`key` is `item.id`, `value` is always a string: `"true"`/`"false"` for `toggle`, number string for `slider`/`stepper`, selected `option.id` for `segmented`/`pills`, `"pressed"` for `button`). The host does **not** persist settings automatically; write the value to `purah.storage` and echo it back from `settingsSchema(ctx)`. Automatically refreshes and rebuilds windows afterward. |
| `onRailTap` | `(subItemId, ctx)` | `boolean` | Handles taps on the 8pt rail bar (`subItemId` is `null` in composite mode). Return `true` to suppress the host's default expand and haptic; return `false` to keep default behavior. Automatically bumps `renderRevision`. |
| `onMount` | `()` | `void` | Called when the pod mounts on a rail. |
| `onUnmount` | `()` | `void` | Called when the pod unmounts. |
| `onPollingTick` | `(ctx)` | `void` | Host-managed periodic tick driven by `manifest.pollingInterval > 0` (seconds; `1.0` is the floor, use `>= 10.0` for coarse metrics). Runs whenever the pod is enabled, **even while the drawer is collapsed**, and automatically bumps `renderRevision` after each tick. |
| `dynamicBarColorHex` | `(ctx)` | `"#RRGGBB" \| null` | Dynamic rail bar color override. Exporting this enables `usesAdaptiveTelemetryColor`. |
| `dynamicAccentColorHex` | `(ctx)` | `"#RRGGBB" \| null` | Dynamic accent color override for the pod (honored when monochrome mode is off and no user custom pod color is set). |

### 3.5 Track 1 non-node hook JSON contracts (Authoritative reference)

The host decodes all non-node payloads with Swift `Codable`. Property names must match exactly (wrong or missing required keys decode silently to `nil` or `[]`).

#### 3.5.1 `railBarState` (`PurahABIRailBarState`)

| Field | Type | Required | Notes |
| :--- | :--- | :--- | :--- |
| `style` | `"solid" \| "gauge" \| "segmented"` | Optional (default `"solid"`) | `"solid"` renders a solid bar; `"gauge"` / `"segmented"` (or supplying `ratio`/`segments`) renders a filled gauge bar. |
| `ratio` | `number` (`0.0...1.0`) | Optional | Single-segment gauge fill ratio (alternative to `segments`). |
| `segments` | `Array<{ id: string, ratio: number, colorHex?: string, isAlerting?: boolean }>` | Optional | Multi-segment gauge; omit `colorHex` to follow the active theme accent. |
| `colorHex` | `"#RRGGBB"` | Optional | Omit to follow the active theme accent. |
| `hasContent` | `boolean` | Optional (default `true`) | Controls filled vs hollow state in `"solid"` mode. |
| `isGradient` | `boolean` | Optional (default `false`) | Enables gradient fill in `"solid"` mode. |
| `isAlerting` | `boolean` | Optional (default `false`) | Set `true` with `manifest.supportsAlerts: true` to trigger edge alerts. |
| `minimumVisibleFill` | `number` | Optional (default `4.0`) | Minimum visible bar fill height in points. |
| `accessibilityValueLabel` | `string` | Optional | VoiceOver value string (for example `"2 of 8 cups"`). |

#### 3.5.2 `headerAccessory` (`PurahHeaderAccessoryDescriptor`) and `menuOptions` (`PurahHeaderMenuOption`)

Without `menuOptions`, `headerAccessory` renders as a read-only pill badge. With `menuOptions`, it renders as a dropdown menu and calls `onHeaderAction(option.id, ctx)` when an option is selected. Return `null` to hide the accessory.

- Top-level fields: `text: string` (**required**, keep `<= 10` chars), `systemIcon?: string`, `colorHex?: string`, `isSelected?: boolean` (default `false`), `isEmphasized?: boolean` (default `false`), `menuOptions?: PurahHeaderMenuOption[]`.
- **Exact `PurahHeaderMenuOption` fields** (note `isDisabled`, **not** `isDestructive`):
  `{ id: string, title: string, systemIcon?: string, isSelected?: boolean, isDisabled?: boolean }`.

```javascript
headerAccessory: function(ctx) {
    return {
        text: "25m",
        systemIcon: "timer",
        isSelected: false,
        menuOptions: [
            { id: "preset:25", title: "Classic (25m)", systemIcon: "flame.fill", isSelected: true, isDisabled: false },
            { id: "preset:50", title: "Deep Work (50m)", systemIcon: "scope", isSelected: false, isDisabled: false }
        ]
    };
}
```

#### 3.5.3 `headerTrailingItems` (`PurahHeaderTrailingItem[]`)

Fields per item: `id: string` (**required**), `systemIcon: string` (**required**), `help: string` (**required**, tooltip text), `colorHex?: string`, `isActive?: boolean` (default `false`), `isEmphasized?: boolean` (default `false`), `isDestructive?: boolean` (default `false`), `menuOptions?: PurahHeaderMenuOption[]`. Plain buttons invoke `onHeaderAction(item.id, ctx)`; menu items invoke `onHeaderAction(option.id, ctx)`.

#### 3.5.4 `steppedItems` (`PurahABISubItem[]`)

| Field | Type | Required | Default and behavior |
| :--- | :--- | :--- | :--- |
| `id` | `string` | **Required** | Unique sub-item ID passed as `subItemId` to `renderSteppedRowAccessory` and `renderSteppedBody`. |
| `title` | `string` | **Required** | Primary chip label. |
| `subtitle` | `string` | Optional | Secondary compact line beneath the title. |
| `systemIcon` | `string` | Optional | Defaults to `"circle.fill"`. |
| `badge` | `string` | Optional | Short trailing pill on standard chips (for example `"3/8"`). |
| `state` | `"normal" \| "ongoing" \| "alerting" \| "inactive" \| "running"` | Optional | Defaults to `"normal"`; `"alerting"` activates edge alerts. |
| `gaugeRatio` | `number` (`0.0...1.0`) | Optional | Rail bar fill ratio; also controls row fill width when `showsRowFill: true` and `gaugeStyle: "solid"`. |
| `gaugeStyle` | `"solid" \| "segmented" \| "wave" \| "none"` | Optional | Defaults to `"none"`; set `"solid"` for filled gauges and row fills. |
| `gaugeValue` | `string` | Optional | Trailing monospaced readout (for example `"25:00"` or `"75%"`) rendered when `showsRowFill: true && gaugeStyle: "solid"`. |
| `showsRowFill` | `boolean` | Optional | Defaults to `false`; set `true` with `gaugeStyle: "solid"` for a horizontal progress-band row style. |
| `tintColorHex` | `"#RRGGBB"` | Optional | **Recommended to omit** so stepped chips automatically inherit the active theme accent. |
| `isPinned` | `boolean` | Optional | Defaults to `false`; pin state is owned by the host, so normally omit. |

#### 3.5.5 `decomposedPolicy` (`PurahABIDecomposedPolicy`)

- `maxRailItems: number` (**required**, for example `3` or `4`; items beyond this count fold into `+N more`)
- `minChipHeight: number` (**required**, minimum chip height in pt, recommended `36...56`)
- `maxChipHeight: number` (**required**, maximum chip height in pt, recommended `160...185`)
- `spacing: number` (**required**, gap between chips in pt, recommended `2.5`)
- `overflowStrategy?: "smartFold" | "truncate" | "compactScale"` (defaults to `"smartFold"`, generating the `+N more` chip)

#### 3.5.6 `settingsSchema` (`PurahPluginSettingSection[]`) (Layer 2 Settings contract)

`settingsSchema(ctx)` returns an array of `PurahPluginSettingSection` objects:
- **Section fields**: `id: string` (**required**), `title: string` (**required**), `subtitle?: string`, `icon?: string` (default `"gearshape.fill"`), `iconColorHex?: string`, `items: PurahPluginSettingItem[]` (default `[]`).
- **Common item fields**: `id: string` (**required**, passed as `key` to `onSettingChanged`, **not** named `key`), `title: string` (**required**), `subtitle?: string`, `type: string` (**required**).
- **Exact typed value fields for all 7 control types** (never use a generic `value` key):

| `type` | Required / value field | Options and bounds | `value` passed to `onSettingChanged(key, value, ctx)` |
| :--- | :--- | :--- | :--- |
| `"toggle"` | `boolValue: boolean` | None | `"true"` or `"false"` |
| `"segmented"` | `stringValue: string`, `options: [{ id, title }]` | Option keys must be `id` and `title` (**not** `value`/`label`) | Selected `option.id` |
| `"pills"` | `stringValue: string`, `options: [{ id, title }]` | Optional `badgeText: string` | Selected `option.id` |
| `"slider"` | `doubleValue: number` | `minValue: number` (default `0`), `maxValue: number` (default `100`), `step: number` (default `1`), `badgeText?: string` | Number string (for example `"25.0"`) |
| `"stepper"` | `doubleValue: number` | `minValue: number` (default `0`), `maxValue: number` (default `10000`), `step: number` (default `1`), `badgeText?: string` | Number string (for example `"6.0"`) |
| `"button"` | `buttonTitle?: string` (defaults to `title`) | `systemIcon?: string`, `role?: "default" \| "accent" \| "destructive"` | `"pressed"` |
| `"info"` | `stringValue: string` (trailing read-only text) | `systemIcon?: string` | None (read-only) |

Complete 7-control example:

```javascript
settingsSchema: function(ctx) {
    return [
        {
            id: "general",
            title: "Focus Settings",
            subtitle: "Stored in isolated plugin storage",
            icon: "timer",
            items: [
                { id: "autoBreak", title: "Auto Start Break", subtitle: "Begin break after sprint", type: "toggle", boolValue: true },
                { id: "mode", title: "Timer Mode", type: "segmented", stringValue: "pomodoro", options: [{ id: "pomodoro", title: "Pomodoro" }, { id: "deep", title: "Deep" }] },
                { id: "duration", title: "Sprint Length", type: "pills", stringValue: "25", badgeText: "25m", options: [{ id: "15", title: "15m" }, { id: "25", title: "25m" }, { id: "50", title: "50m" }] },
                { id: "dailyGoal", title: "Daily Goal", type: "stepper", doubleValue: 6, minValue: 2, maxValue: 12, step: 1, badgeText: "6 sprints" },
                { id: "alertVolume", title: "Break Ratio", type: "slider", doubleValue: 20, minValue: 5, maxValue: 50, step: 5, badgeText: "20%" },
                { id: "resetStats", title: "Reset Today", subtitle: "Clear completed count", type: "button", buttonTitle: "Reset", systemIcon: "arrow.counterclockwise", role: "destructive" },
                { id: "versionInfo", title: "Runtime", type: "info", stringValue: "Track 1 JS", systemIcon: "bolt.fill" }
            ]
        }
    ];
}
```

### 3.6 `PurahDeclarativeNode` JSON reference

Every node object requires a flat `"type"` string discriminator. Malformed payloads or unknown `"type"` values fail closed (`PurahDeclarativeNode.decode` returns `nil`) without crashing SwiftUI.

| `type` | Required fields | Optional fields and valid values | Native host rendering |
| :--- | :--- | :--- | :--- |
| `"vstack"` | `children: [Node]` | `spacing: number` (default `8`), `alignment: "leading" \| "center" \| "trailing"` (default `"leading"`) | Vertical SwiftUI `VStack`. |
| `"hstack"` | `children: [Node]` | `spacing: number` (default `8`), `alignment: "top" \| "center" \| "bottom"` (default `"center"`) | Horizontal SwiftUI `HStack`. |
| `"card"` | `children: [Node]` | `title: string`, `subtitle: string` | Native `.liquidCardBackground()` card inheriting theme grain, top light sheen, inner/outer shadow stacks, multi-pass strokes, and custom theme chrome (such as Sheikah runes). |
| `"text"` | `text: string` | `style: "title" \| "headline" \| "body" \| "caption" \| "mono" \| "metric"` (default `"body"`), `tone: "accent" \| "success" \| "warning" \| "danger" \| "neutral"`, `colorHex: "#RRGGBB"`, `lineLimit: integer` | Theme-adapted typography (`tokens.displayFont`, `tokens.bodyFont`, `tokens.monoFont`) and adaptive ink contrast. |
| `"badge"` | `text: string` | `tone`, `colorHex: "#RRGGBB"` | Tinted capsule pill adapted to `tokens.isDark` and theme stroke width. |
| `"metricRing"` | `value: string`, `progress: number` (`0.0..1.0`) | `unit: string`, `subtitle: string`, `rightTitle: string`, `rightSubtitle: string`, `tone`, `colorHex: "#RRGGBB"` | 46pt gradient progress gauge (with automatic theme glow when `tokens.glowEnabled`) beside monospaced readouts and status labels. |
| `"barChart"` | `bars: [{ id, label, ratio, isHighlighted?, tone?, colorHex? }]` | `height: number` (default `36`, minimum `24`) | Equal-width gradient bar chart seated inside a native `.purahRecessedWell()` cavity with monospaced axis labels. |
| `"progressRow"` | `title: string`, `progress: number` (`0.0..1.0`) | `subtitle: string`, `trailing: string`, `tone`, `colorHex: "#RRGGBB"`, `actionId: string` | Labeled progress bar with a `.purahRecessedWell()` track. Setting `actionId` renders it as an interactive `.liquidCardBackground()` row that invokes `onAction(actionId, ctx)`. |
| `"button"` | `id: string`, `title: string` | `systemIcon: string`, `subtitle: string`, `style: "standard" \| "accent" \| "destructive" \| "ghost"` (default `"standard"`), `tone`, `colorHex: "#RRGGBB"`, `help: string` | `standard`, `accent`, and `destructive` render with `TactileKeycapButtonStyle` keycap surfaces and press kinematics; invokes `onAction(id, ctx)`. |
| `"buttonRow"` | `items: [{ id, title, systemIcon?, subtitle?, style?, tone?, colorHex?, help? }]` | None | Equal-width horizontal row of tactile keycap buttons with 6pt spacing and label scaling. |
| `"divider"` | None | None | Hairline separator using `tokens.hairlineBorder` and `tokens.geometry.borderWidth`. |
| `"spacer"` | None | `minLength: number` | SwiftUI `Spacer(minLength:)`. |

**Node rendering notes**:
- **Icon-only buttons**: `button` accepts an empty `title: ""` paired with `systemIcon` and `help`, which is ideal for compact inline controls in `renderSteppedRowAccessory`.
- **`metricRing` layout**: The 46pt ring displays `value` and `unit` inside; the right column stacks `rightTitle`, monospaced `rightSubtitle`, and theme-tinted `subtitle`.
- **Density and clamping**: `barChart.bars[].ratio` is clamped to `0.0...1.0` (keep `5-7` bars max in a 260-300pt drawer); keep `buttonRow` to `2-3` items; omitting `lineLimit` on `text` allows multi-line wrapping.
- **No inline text input**: Track 1 v1 has no inline text-field node; use `settingsSchema` for configuration or Track 2 for text editors.

### 3.6.1 Component coverage and extension policy

Track 1 is a **stable semantic subset**, not a full UI framework. Its 12 nodes cover cards, text, badges, metric rings, bar charts, progress rows, buttons, button rows, dividers, and spacing. List rows, section headers, empty states, icon buttons, toggles, pickers, sliders, text fields, grids, and images are not declarative nodes yet.

That is a boundary, not an oversight:

1. **Keep Track 1 small and stable.** Add a node only when at least two real plugins need the same semantic component and the host can theme it safely. Do not pre-build a parallel SwiftUI widget tree for hypothetical future use.
2. **Track 2 is the arbitrary-layout escape hatch.** External Swift plugins can write SwiftUI directly, read the semantic tokens in `context.theme`, and use `PurahExternalElevatedCard`, `PurahExternalRecessedField`, `PurahExternalTactileButton`, and the settings rows. New layouts do not require a host change as long as they do not hardcode theme IDs or fixed colors.
3. **Components must accept theme tokens.** Every plugin-facing component should take `PurahExternalThemeTokens` as an optional input and resolve color, font design, radius, border, and control accent from it. System `.accentColor`, `.red`, and `.primary` are fallbacks for older hosts or missing themes only.
4. **Future themes do not need per-component adaptation.** Themes provide `PurahSurfaceTokens` / `surfaceSpec` and semantic tokens; components consume them, so new themes apply automatically. Extra work is only needed when a component bypasses the tokens or hardcodes a material or color.

### 3.7 Height budget, scrolling contract, and theme-first styling (Essential)

1. **Co-planar height budget and mandatory scrollability (Composite, Stepped, and `+N more`)**:
   - Purah enforces physical co-planar bezel sliding (`drawerHeight == barHeight`) and clips cards to their rail slot height.
   - For Track 1 JavaScript plugins, the host automatically wraps `renderDrawer`, `renderSteppedBody`, and `renderOverview` (`+N more`) in `PurahScrollableBody` (vertical scrolling, hidden overlay indicators, size-based bounce, non-focusable). Inline `renderSteppedRowAccessory` views are not wrapped in a scroll view.
   - Even with host scroll protection, design primary content and actions to fit comfortably inside `minimumDrawerHeight` (`170-220pt`) so key controls remain visible without scrolling at typical slot heights.
2. **Header width budget (never truncate titles to `...`)**:
   - Drawers are typically `260-300pt` wide and reserve space on the right for host gear and pin controls.
   - Keep `manifest.displayName` short (`<= 14` chars), `headerAccessory.text` concise (`<= 10` chars), and `headerTrailingItems` to `1-2` icon buttons.
3. **Theme-first styling (never hardcode primary `colorHex`)**:
   - Do **not** hardcode hex colors on `metricRing`, `barChart`, `button`, `progressRow`, or `steppedItems[].tintColorHex`. Hardcoded colors freeze those elements in a static hue when the user switches between **Liquid Native**, **Sheikah Slate**, **Daylight Paper**, **Tactile Studio**, or imported theme packs.
   - Omit color fields to inherit the active theme's `tokens.primaryAccent` (automatically honoring user custom pod colors and monochrome mode). Use semantic `tone` (`"accent"`, `"success"`, `"warning"`, `"danger"`, `"neutral"`) for state distinction, and reserve `colorHex` strictly for user-owned external data categories.
   - Group primary content inside `card` nodes so `.liquidCardBackground()`, `TactileKeycapButtonStyle`, and `.purahRecessedWell()` deliver authentic per-theme materials, grain, shadows, and custom chrome.

### 3.8 Crash isolation and zero-restart hot reload

- **Runtime error boundary**: If a hook throws an uncaught JavaScript exception, `JSPluginSandbox` records the message and line number in `lastError` and switches `runtimeState` to `.error(message)`. `PurahDeclarativeViewRenderer` renders an in-drawer **Plugin Runtime Error** card with the message and a **Retry** button (initial script syntax or boot errors stay latched until **Reload**).
- **Zero-restart hot reload**: Edit `main.js` or `manifest.json` on disk and click **Reload** on the plugin card in **Market (Plugins)** (or re-select the folder via **Dev: Load Package...**). `JSPluginLoader.reloadPlugin` unmounts the pod, calls `invalidate()` on the old `JSPluginSandbox` to drop its `JSContext` and `JSVirtualMachine`, reads the updated files from disk, and re-mounts the fresh pod in the same process.

---

## 4. Track 2: ABI v1 Tactile Surfaces & Automatic Multi-Theme Adaptation (Essential)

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

### 4.1 The Three Tactile SDK Primitives

1. **Raised Information Card (`+Z`) — `PurahExternalElevatedCard`**
   ```swift
   PurahExternalElevatedCard(context: session.context, cornerRadius: nil) {
       // Card content (automatically receives 10pt padding)
   }
   ```
   - Driven purely by parametric `theme?.resolvedSurfaceSpec`: automatically renders top light sheen (`topLightSheenStrength` / `sheenSpecularCrispness`), multi-layer outer shadows (`PurahExternalSeatedShadowStackBackground`), inner shadows (`PurahExternalInnerShadowStackOverlay`), and multi-pass strokes (`PurahExternalStrokeStackOverlay`) with zero per-theme branching. Pass `cornerRadius: nil` to follow `theme?.cardRadius` automatically.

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

### 4.2 Exact `PurahExternalThemeTokens` & `PurahExternalContext` Signatures

These definitions match `PurahExternalPluginSDK.swift` verbatim (ABI v1):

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
    // Surface physics & tactile tokens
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
    // Orthogonal parametric surface spec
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
    public let hostABIVersion: String  // Generation of the host that produced this payload
    public let capabilities: [String]  // Capabilities the host actually implements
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

Both new fields decode with defaults (`"1"` and `[]`) so a payload recorded by
an older host still loads. Treat `capabilities` as the authoritative feature
list; `hostABIVersion` is only for diagnostics and coarse fallbacks.

### 4.3 CRITICAL Live-Reactivity Pattern (`purahUpdateContext` + `@Observable` `PluginViewSession`)

When the user switches themes, toggles Dark/Light mode, changes the plugin accent color, pins/unpins a drawer, or resizes a pod while the drawer is open, the host does **NOT** recreate your `NSHostingView`. Instead, it pushes the updated `PurahExternalContext` JSON to `@_cdecl("purahUpdateContext")`.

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

## 5. Track 2: Complete C-ABI Reference & Wire Schemas

### 5.0 ABI Generations & Capability Negotiation

The ABI number is a **major generation**, not the app version. It only moves
when a change would break existing plugins. Purah ships a single clean **ABI v1**
(`PurahPluginABI.current = "1"`, `supportedMajorVersions = 1...1`).

Every native plugin **must** export `purahPluginABIVersion` returning `"1"` (for
example via `PurahExternalPluginABI.abiVersion()`). A missing symbol, empty
string, or major version outside `1...1` (such as `"0"`, `"2"`, or non-numeric
strings) is rejected at `dlopen` rather than called through an incompatible
function table.

**Branch on capabilities, not on the number.** Every context payload carries
`hostABIVersion` and `capabilities`. A future host may add additive
capabilities without moving the major generation, so always branch on capability
presence:

```swift
guard PurahExternalPluginABI.host(context, supports: "context.themeTokens") else {
    return fallbackDrawer
}
```

The 22 advertised capability names are `context.live`,
`context.themeTokens`, `context.grantedPermissions`, `drawer.composite`,
`drawer.stepped`, `drawer.overview`, `header.accessory`, `header.trailing`,
`settings.schema`, `rail.state`, `rail.dynamicColor`, `rail.activity`, `rail.refresh`, `polling.hostTimer`,
`ai.ask`, `ai.context`, `ai.actions`, `alerts.edge`, `alerts.pod`, `contextMenu.custom`, `handoff.receive`, and `handoff.send`. They are the single list in
`PurahPluginABI.capabilities`; the SDK's `PurahExternalPluginABI.capabilities`
is only the compile-time vocabulary.

### 5.1 Complete C-ABI Symbol Table (`dlsym` Entry Points)

| C-ABI Symbol | Signature | Required / Optional | Purpose |
| :--- | :--- | :--- | :--- |
| `purahPluginManifestJSON` | `() -> UnsafePointer<CChar>` | **Required** | Static JSON manifest string |
| `purahPluginABIVersion` | `() -> UnsafePointer<CChar>` | **Required** | Returns `"1"` (missing or mismatched version is rejected at load time) |
| `purahSetHostActionBridge` | `(PurahABIHostActionCallback) -> Void` | **Recommended** | Host action callback bridge (already implemented inside `PurahExternalPluginSDK.swift`) |
| `purahCreateDrawerViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | **Required** | Returns retained `NSHostingView` pointer for the **composite drawer body content** |
| `purahUpdateContext` | `(UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void` | **Strongly Recommended** | Pushes updated `PurahExternalContext` into an existing view (`takeUnretainedValue()`) |
| `purahRailBarStateJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Recommended | Returns `PurahExternalRailBarState` JSON (`"solid"`, `"gauge"`, or `"segmented"`) for the composite 8pt edge rail bar |
| `purahHeaderAccessoryJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `PurahExternalHeaderAccessory` JSON (badge or dropdown menu next to title) |
| `purahHeaderTrailingItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `[PurahExternalHeaderTrailingItem]` JSON (20×20pt trailing header buttons/menus) |
| `purahOnHeaderAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | Optional | `(contextJSON, actionIdPtr)` — handles header menu option or trailing button clicks |
| `purahSettingsSchemaJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | **Recommended** | Returns `[PurahExternalSettingSection]` JSON for native host-rendered Layer 2 settings |
| `purahOnSettingChanged` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | **Recommended** | `(contextJSON, key, value)` — declarative setting mutation callback |
| `purahCreateSettingsViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | Optional | Custom Layer 3 settings `NSView` factory (compose with `PurahExternalSettingsCard`) |
| `purahSteppedItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `[PurahExternalSubItem]` JSON to enable Stepped Chips mode |
| `purahDecomposedPolicyJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `PurahExternalDecomposedPolicy` JSON (read once at load) |
| `purahCreateSteppedRowAccessoryWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | Optional | `(contextJSON, subItemId)` → compact inline row action placed to the left of `⚙️ 📌`; return `nil` for unknown id |
| `purahCreateSteppedDrawerContentWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | Optional | `(contextJSON, subItemId)` → progressive-disclosure body rendered below the host row when stretched tall (`>= 48pt`); return `nil` for unknown id |
| `purahCreateOverviewDrawerContentWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | Optional | Content-only view for the `+N more` merged overview drawer (exclude `context.visibleSubItemIds`; never draw a second header) |
| `purahOnRailBarTapWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32` | Optional | `(contextJSON, subItemId)` tap handler; return `1` if handled, `0` for default host expand + haptic |
| `purahOnMount` / `purahOnUnmount` | `() -> Void` | Optional | Lifecycle hooks when mounted or unmounted from a rail |
| `purahDynamicBarColorHex` / `purahDynamicAccentColorHex` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Live `"#RRGGBB"` color override for rail bar or drawer accent |
| `purahActivityState` | `() -> UnsafePointer<CChar>?` | Optional | Returns `"idle"` or `"working"` (`"working"` drives the host rail activity sweep and suppresses conflicting alert beacons) |
| `purahContextMenuItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `[PurahExternalMenuItem]` JSON contributing actions to the host's themed right-click menu |
| `purahOnContextMenuAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | Optional | `(contextJSON, actionId)` — receives clicked menu item ids from rail menus or `showContextMenu` |
| `purahAcknowledgeAllAlerts` | `() -> Void` | Optional | Notifies the plugin when the user acknowledges all alerts on its pod |
| `purahOnPollingTick` | `(UnsafePointer<CChar>) -> Void` | Optional | Host-managed timer tick (requires `pollingInterval` in manifest; never spawn private `Timer`s) |
| `purahHandleAIResponse` | `(UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void` | Optional | `(requestId, answer, error)` return leg for `PurahHostBridge.shared.askAI` |
| `purahGetAIContext` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `PurahExternalAIContextContribution` JSON contributing read-only workspace context to the Personal Assistant AI (JS equivalent: `getAIContext(ctx)`) |
| `purahGetAIActions` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `[PurahExternalAIActionDescriptor]` JSON declaring user-approved assistant actions (JS equivalent: `getAIActions(ctx)`) |
| `purahExecuteAIAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | `(contextJSON, actionId, parametersJSON)` executes a user-approved plugin AI action and returns `PurahExternalAIActionExecutionResult` JSON (JS equivalent: `executeAIAction(actionId, params, ctx)`) |
| `purahHandoffTargetsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | Returns `[PurahExternalHandoffTarget]` JSON declaring cross-pod handoff targets (automatically exposed in "Send to…" submenus and rail drops) |
| `purahReceiveHandoff` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32` | Optional | `(contextJSON, targetId, payloadJSON)` receives a validated cross-pod handoff payload; return `1` if handled |
| `purahRenderDeclarativeTreeJSON` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>?) -> UnsafePointer<CChar>?` | Optional | `(contextJSON, surface, subItemId?)` out-of-process (`PurahPluginHost`) declarative UI tree entry point returning `PurahExternalDeclarativeNode` JSON |
| `purahRenderDrawerJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | Optional | `(contextJSON)` simplified out-of-process declarative drawer entry point returning `PurahExternalDeclarativeNode` JSON |
| `purahOnDeclarativeAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | Optional | `(contextJSON, actionId, payloadJSON)` receives interactive actions emitted by out-of-process declarative UI nodes |

> **Host-owned chrome rule.** The rail bar, header accessory, and header trailing tools are drawn exclusively by the host; plugins return JSON descriptors (`purahRailBarStateJSON`, `purahHeaderAccessoryJSON`, `purahHeaderTrailingItemsJSON`) instead of custom chrome views.

> **Loading and trust boundaries.** Plugins are opened with `RTLD_LOCAL`, so
> they cannot publish symbols into the host's global namespace or interpose
> another plugin. The host action bridge refuses any `pluginId` this process
> did not load, so a dylib cannot drive a built-in pod or another plugin's pod.
> Ids owned by built-in pods (`vitals`, `scripts`, `terminal`, `notes`,
> `shelf`, `music`, `calendar`, `todo`, `clipboard`, `ai`) are rejected at
> install time.

> ⚠️ **Pointer & ARC Memory Safety**:
> 1. For static C-strings (ABI version, manifest JSON, fixed color hexes), always use Swift 6 thread-safe `PurahCStringPool.internStatic(_:)`. For dynamic JSON responses, use `.toCString()` or `.encodeListToCString(...)` (backed by `PurahCStringPool.publishTransient(_:)`, a 64-slot ring buffer). **Never** return a dangling pointer from `String.withCString`, and avoid relying on `(string as NSString).utf8String` autorelease pools!
> 2. In `purahUpdateContext`, always unwrap `viewPtr` with `Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()` — **never** `takeRetainedValue()`.

### 5.2 JSON Wire Schemas & SDK Models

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

### 5.3 Host Bridge (`PurahHostBridge.shared`) & Calling AI (`askAI`)

`PurahExternalPluginSDK.swift` exports `purahSetHostActionBridge` automatically. Call `PurahHostBridge.shared`:
- `expand(pluginId:)` / `dismiss(pluginId:)` / `togglePin(pluginId:)`
- `showToast(pluginId:message:)` / `showWarning(pluginId:message:)`
- `openSettings(pluginId:)` / `requestLayoutRecalculation(pluginId:)`
- `performHaptic(pluginId:type:)` (`"alignment"` or `"levelChange"`)
- `setDecomposed(pluginId:_:)` (toggles and persists composite vs stepped mode)
- `askAI(pluginId:requestId:prompt:system:privacy:)` (`privacy`: `"remote"` or `"localOnly"`)
- `sendHandoff(pluginId:payload:targetPluginId:targetId:)` (sends a validated handoff payload to another enabled pod; JS plugins use `purah.sendHandoff(payload, targetPluginId, targetId)` and export `handoffTargets(ctx)` / `onReceiveHandoff(targetId, payload, ctx)`)

**Calling AI Rules**:
1. Declare `"usesAI": true` in `purahPluginManifestJSON` (otherwise the host replies with an error and never hits the provider).
2. Export `@_cdecl("purahHandleAIResponse")` receiving `(requestIdPtr, answerPtr, errorPtr)`. Exactly one of `answerPtr` or `errorPtr` is non-nil; copy C-strings immediately via `String(cString:)`.
3. `"localOnly"` is a strict promise: only `.appleIntelligence` qualifies as local; if the user's active provider is remote or a CLI agent, the host **refuses** the request instead of silently downgrading. `<think>` reasoning tags are stripped automatically.
4. Never call `askAI` inside SwiftUI `body`; trigger it only from explicit user actions.

### 5.4 Declarative Drawer Headers & 3-Layer Settings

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

### 5.5 Permissions & Code Signing
- **TCC Permissions**: macOS attributes every TCC prompt to the host bundle (`com.rheatin.purah`). External `.dylib` plugins declare required capabilities in `"permissions"` and read `context.grantedPermissions` at runtime; the user grants them in Purah Settings → System → Permissions.
- **Code Signing & Library Validation**: Purah enables `com.apple.security.cs.disable-library-validation` in `Purah.entitlements` so `Dev: Load Package...` can load locally compiled `.dylib`s without matching Team IDs, while `SecStaticCodeCheckValidity` still checks binary seal integrity (standard `swift build -c release` on Apple Silicon macOS already produces a valid ad-hoc signature).

### 5.6 Runtime limits for sandboxed plugins

The host enforces these at the boundary. A plugin does not configure them, and
built-in pods are unaffected.

| Limit | Value | What happens |
| :--- | :--- | :--- |
| JavaScript entry-point time | 2 seconds | A runaway loop is terminated with `JavaScript execution terminated.` and the drawer enters its error state |
| Declarative node payload | 512 KiB, nesting depth 32 | Oversized or deeply nested JSON is rejected before `JSONDecoder` recurses |
| One storage value | 256 KiB | The write is dropped and a runtime error is recorded |
| Storage keys per plugin | 256 | New keys are refused past the cap |
| Log output | 200 messages per minute | Further messages are suppressed with one notice per window |
| Polling interval | 1 second floor | A declared `pollingInterval` below 1 is clamped; it is never rejected |

The execution limit is installed through
`JSContextGroupSetExecutionTimeLimit`, which is resolved at runtime. On a
system that lacks it the host logs a warning and keeps loading plugins.

`purah.log` and `console.*` share one bucket per plugin. Use them for
diagnostics, not for a per-frame data feed; put changing state in the rendered
node instead.

---

## 6. Track 2: Complete Compilable External Plugin Example (`Examples/PurahExamplePlugin`)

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
    return PurahExternalPluginABI.abiVersion()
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

## 7. Local development and hot-reload workflow

### Track 1 (JavaScript lightweight plugins, zero restart)

1. Create a folder containing `manifest.json` and `main.js` (or `index.js` or the relative path in `manifest.entry`). Do not add `Package.swift`.
2. Open Purah Preferences (`Cmd + ,`), open **Market (Plugins)**, click **Dev: Load Package...**, and select the plugin folder.
3. Confirm installation in the review sheet. Purah mounts the pod on the edge rail immediately with zero restart.
4. Edit `main.js` or `manifest.json` on disk, then click **Reload** on the installed plugin card in **Market (Plugins)** (or re-select the folder with **Dev: Load Package...**). `JSPluginLoader.reloadPlugin` disposes the old `JSContext` and mounts the updated script in the same process with zero restart.

### Track 2 (Native Swift C-ABI plugins)

1. Create a standalone directory with `Package.swift` (`.library(..., type: .dynamic, ...)`), copy `PurahExternalPluginSDK.swift` verbatim, and write your plugin source.
2. Open Purah Preferences (`Cmd + ,`), open **Market (Plugins)**, click **Dev: Load Package...**, and select the folder containing `Package.swift` or a prebuilt `.dylib`.
3. Purah runs `swift build -c release`, checks the code signature and ABI version, and mounts your pod via `dlopen`.
4. After editing source files, click **Rebuild / Update** on the plugin card. When a `.dylib` at the same path is already mapped into the running process, macOS `dlopen` keeps the resident image; click **Restart & Load** when prompted to relaunch Purah with the newly compiled binary.

> **Code required**: **Dev: Load Package...** accepts a JavaScript plugin folder (`manifest.json` plus its entry script), a Swift Package folder (`Package.swift`), or a built `.dylib`. A folder with only `manifest.json` and no script or Swift package is rejected.

---

## 8. Track 3: Built-in host plugin reference (`PurahPodPlugin`, Purah repo only)

> **For contributors working inside the Purah repository only.** Standalone plugins must use Track 1 (Section 3) or Track 2 (Sections 4 to 6).

Built-in plugins conform to `PurahPodPlugin` (`Sources/PurahUI/Plugins/PurahPodPlugin.swift`), describe the 8pt rail bar via `PurahRailBarDescriptor` (`.solid`, `.gauge`, `.audioWave`), declare `settingsSections(store:)` / `headerAccessory(context:)` / `headerTrailingItems(context:)`, and consume:
- `PurahPluginContext` (`edge`, `railWidth`, `slotHeight`, `drawerWidth`, `isExpanded`, `isPinned`, `accentColor`, `palette`, `visibleSubItemIds`, `requestExpand(_:)`, `requestDismiss(_:)`, `togglePin(_:)`, `acknowledgeAlert(id:)`, `requestLayoutRecalculation()`, `openSettings()`, `showToast(_:_:)`, `showWarning(_:)`, `performHaptic(_:)`, `playSound(_:)`, `requestCapability(_:)`).
- `ScopedPluginStorage` + `PurahPluginFileStorage` + `PurahDiskRepository<Item>` (**Star Protection Immunity Rule**: items with `isFavorite == true` are immune to retention expiration and disk quota pruning).
- Pod Presentation Kit: `PurahAdaptiveTierDrawer` (8pt hysteresis), `PurahScrollableBody`, `PurahOverviewList(showsHeader: false)`, `PurahDeclarativeSettingsView`, `PurahSettingsControls`, and `PurahAIService.ask(_:system:privacy:)`.

---

## 9. Agent pre-delivery self-verification checklist

### 9.1 Track 1 (JavaScript plugin) checklist and offline verification

Run a quick offline check from your plugin folder before loading:

```bash
python3 -m json.tool manifest.json >/dev/null && echo "PASS: manifest.json valid JSON"
node --check main.js && echo "PASS: main.js valid JS syntax"
```

Then confirm each item:
1. **[ ] Valid folder layout**: Contains `manifest.json` and its entry script (`main.js`, `index.js`, or relative `manifest.entry`), with no `Package.swift`, no `require()`, and no symlinks escaping the folder.
2. **[ ] Valid manifest and header budget**: `id` matches `^[A-Za-z0-9._-]{1,64}$` with no collision against built-in IDs; `minimumDrawerHeight >= 120.0` and `preferredDrawerHeight >= minimumDrawerHeight + 24.0`; `displayName <= 14` chars, `headerAccessory`, and `headerTrailingItems` fit without truncating the title to `...`.
3. **[ ] Exact node and non-node wire contracts**: `renderDrawer`, `renderSteppedRowAccessory`, `renderSteppedBody`, and `renderOverview` use only the 12 `PurahDeclarativeNode` types; `settingsSchema` uses `id`, `boolValue`/`stringValue`/`doubleValue`, `minValue`/`maxValue`/`badgeText`, and `options: [{ id, title }]`; `menuOptions` uses `isDisabled` (not `isDestructive`).
4. **[ ] Height budget and scrollability**: Primary actions stay visible at default height, and overflowing content scrolls smoothly in composite, stepped body, and `+N more` overview modes without unreachable clipped controls.
5. **[ ] Theme-first styling**: Primary controls and `steppedItems` avoid hardcoded `colorHex` or `tintColorHex` (omit color or use semantic `tone`), and switching across **Liquid Native**, **Sheikah Slate**, **Daylight Paper**, and **Tactile Studio** updates materials and accents live.
6. **[ ] State persistence and refresh**: User actions and `onSettingChanged` persist values via `purah.storage.set` and reflect them back in `settingsSchema(ctx)` and view hooks.
7. **[ ] Clean load and zero-restart reload**: Loading via `JSPluginLoader` or **Dev: Load Package...** leaves `runtimeState == .ready`, and editing `main.js` followed by **Reload** updates live without restarting Purah.

### 9.2 Track 2 (Native Swift C-ABI) mandatory shell commands

Before delivering a standalone Track 2 plugin, run the following verification commands from the plugin package root and confirm all 14 checklist items:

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

### 9.3 Track 2 (Native Swift C-ABI) 14-item checklist

1. **[ ] Verbatim SDK Copy**: `PurahExternalPluginSDK.swift` was copied unchanged from `Purah.app` or the official repo into `Sources/<Target>/PurahExternalPluginSDK.swift`.
2. **[ ] Valid Dynamic `Package.swift`**: Declares `.library(name: "<Target>", type: .dynamic, targets: ["<Target>"])`, `platforms: [.macOS(.v14)]`, and `dependencies: []`.
3. **[ ] Clean Release Build**: `swift build -c release` completes with exit code `0`, zero errors, and zero Swift 6 concurrency/deprecation warnings.
4. **[ ] Required C-ABI Exports Present**: `nm -gU` confirms `_purahPluginManifestJSON`, `_purahPluginABIVersion` (`"1"`), `_purahCreateDrawerViewWithContext`, `_purahUpdateContext`, and `_purahSetHostActionBridge` are exported (`T`).
5. **[ ] Valid Manifest & Unique ID**: `id` matches `^[A-Za-z0-9._-]{1,64}$` (no leading `.`, no `..`/`/`, no collision with built-in IDs); `defaultEdge`, `preferredZone`, `category`, `permissions`, and `alertStyle` match the exact schema strings in Section 2.
6. **[ ] Valid Composite Height Bounds**: `minimumDrawerHeight >= 120.0` AND `preferredDrawerHeight >= minimumDrawerHeight + 24.0` (never set equal!).
7. **[ ] Non-Clipping & Scrollable in All Modes**: Primary controls fit at `minimumDrawerHeight`, and overflowing content scrolls smoothly in composite, stepped body, and `+N more` overview modes without nested `ScrollView` deadlocks or truncated drawer titles.
8. **[ ] Clean Host Chrome Boundaries**: No custom 8pt rail bar view, no custom card backdrop, no duplicate drawer title bar, and no custom Pin/Gear buttons; header extensions use `purahHeaderAccessoryJSON` / `purahHeaderTrailingItemsJSON`.
9. **[ ] Zero Forbidden Materials**: Zero occurrences of `.ultraThinMaterial`, `.regularMaterial`, `.thinMaterial`, `.thickMaterial`, or `.glassEffect`; all cards, inputs, and buttons use `PurahExternalElevatedCard`, `PurahExternalRecessedField`, and `PurahExternalTactileButton`.
10. **[ ] Zero Theme Branches & Live `purahUpdateContext`**: Uses an `@Observable` `PluginViewSession` + `NSMapTable.weakToStrongObjects()` updated in `purahUpdateContext` with zero `if themeId == ...` branches, re-rendering live on theme switches.
11. **[ ] Stepped & Overview Compliance (if stepped)**: Follows Default Composite Principle (`defaultDecomposed` omitted/`false` unless intended); `purahCreateSteppedDrawerContentWithContext` never repeats chip icon/title/badge; `purahCreateOverviewDrawerContentWithContext` excludes `context.visibleSubItemIds` and draws no second header.
12. **[ ] Declared Permissions & AI Usage**: Any checked `grantedPermissions` capability is declared in `permissions`; any `askAI` call has `"usesAI": true` in the manifest and exports `purahHandleAIResponse`.
13. **[ ] C-String & ARC Pointer Safety**: Static C-strings use `PurahCStringPool.internStatic(...)` and dynamic payloads use `.toCString()` / `.encodeListToCString(...)` (`PurahCStringPool.publishTransient`, never dangling `withCString` pointers); `purahUpdateContext` uses `takeUnretainedValue()`.
14. **[ ] Scoped Persistence & Host Polling**: All `UserDefaults` keys are prefixed with `purah.plugin.<pluginId>.` (files under `context.storageDirectoryPath`); periodic work uses manifest `pollingInterval` + `purahOnPollingTick` with zero private `Timer`s.
