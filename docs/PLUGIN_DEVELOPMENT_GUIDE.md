# Project Purah 插件开发指南

无需修改宿主布局引擎，也无需克隆 Purah 源码仓库，即可为 Project Purah 开发边轨小组件与抽屉卡片。Purah 提供三条插件开发轨道，请按插件的功能边界选择最轻量的运行时。

---

## 0. 轨道选择与快速上手

编写代码前先确定轨道。除非插件必须调用底层 macOS 框架、绘制自定义 AppKit/Metal 视图或需要超过 10 Hz 的连续动画，否则默认选择 Track 1。

### 三轨架构决策对照表

| 维度 | Track 1：JavaScript 轻量插件（默认首选，覆盖 80% 到 90% 市场插件） | Track 2：原生 Swift C-ABI 插件（重型系统能力与自定义渲染） | Track 3：宿主内置插件（仅限核心维护者） |
| :--- | :--- | :--- | :--- |
| **包形态** | 包含 `manifest.json` 与 `main.js`（或 `index.js` / 自定义相对路径 `entry`）的目录 | 独立 Swift 6 Package（`Package.swift` `.dynamic` 动态库）或已编译 `.dylib`，并原样包含 `PurahExternalPluginSDK.swift` | 位于 `Sources/PurahUI/Plugins/BuiltIn/` 的宿主 Swift 源码 |
| **职责与适用场景** | 本地有状态工具、饮水与习惯追踪、番茄钟与专注计时器、日常指标面板、轻量待办清单、本地换算与速查卡片 | 网络请求（GitHub PR/CI、天气、汇率、服务探活）、调用 AI（`askAI`）、打开外部链接或应用、终端模拟器（PTY）、CoreAudio 音频可视化、SMC/IOKit 硬件遥测、系统拖放、富文本/Markdown 编辑器、自定义 Metal/Canvas 渲染 | 随 `Purah.app` 打包分发的官方核心 Pod |
| **边界（不适用场景）** | 当前 v1 沙箱为同步离线运行时：不提供 `fetch`/`http` 网络请求、不提供 `openURL`/Shell 执行、不提供 `askAI`、无内联文本输入节点，也不可调用 macOS 原生框架或超过 10 Hz 的连续动画 | 纯本地状态计数器、计时器与表单类轻量工具（使用 Track 1 可免编译、零重启热更新） | 任何第三方插件或独立仓库 |
| **编译要求** | 零编译，无需安装 Xcode 或 Swift 工具链 | `swift build -c release`（或由 **Dev: Load Package...** 自动后台编译） | 重新编译整个 Purah 宿主应用（`./build.sh` 或 `swift build`） |
| **安装、重载与卸载** | 秒级热安装、零重启 **Reload**、即时热卸载。每个插件运行在独立的 `JavaScriptCore` `JSVirtualMachine` 与 `JSContext` 中 | 首次安装通过 `dlopen` 热挂载。更新当前进程已驻留的 `.dylib` 时，使用一键 **Restart & Load** | 需重新构建并重启 `Purah.app` |
| **崩溃隔离** | 未捕获的 JS 异常由 `JSContext.exceptionHandler` 拦截，在抽屉内渲染错误卡片并提供 **Retry** 按钮，不会拖垮宿主 | 进程内原生二进制代码，非法指针或未捕获陷阱会导致宿主退出 | 进程内宿主原生代码 |
| **主题自动适配** | 100% 原生 SwiftUI 渲染（`PurahDeclarativeNode` + `PurahSurfaceTokens`），无需写 CSS 或任何主题判断代码即可自动适配所有内置主题、Purah-Market 主题与 `.purahtheme` 包 | 通过 `PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton`、`context.theme` 与 `purahUpdateContext` 适配 | 直接使用内部 `PurahSurfaceTokens`、`ThemeManager` 与 UI 组件库 |
| **官方示例** | `Examples/PurahExampleJSPlugin/` | `Examples/PurahExamplePlugin/` | `Sources/PurahUI/Plugins/BuiltIn/` |

### Track 1 快速上手（JavaScript 轻量插件）

1. 新建目录并放入 `manifest.json` 与 `main.js`（目录内不要包含 `Package.swift`）。
2. 通过 `module.exports`、`globalThis.purahPlugin` 或全局函数导出 `renderDrawer(ctx)`，按需补充 `railBarState`、`onAction`、`steppedItems`、`settingsSchema` 等钩子。
3. 打开 Purah 设置（`Cmd + ,`），进入 **Market (Plugins)**，点击 **Dev: Load Package...** 并选中该目录。
4. 修改 `main.js` 后，在已安装插件卡片上点击 **Reload** 即可零重启生效。完整规范见第 3 节。

### Track 2 快速上手（原生 Swift C-ABI 插件）

如果你的插件位于独立仓库且需要 Swift 6、SwiftUI、AppKit、Metal 或底层 macOS 系统框架：

#### Step 1：原样拷贝 `PurahExternalPluginSDK.swift`

按以下顺序查找官方单文件 SDK：
1. 标准安装路径：
   `/Applications/Purah.app/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift`
2. 任意安装路径回退（通过 Spotlight Bundle ID 查找）：
   ```bash
   APP_PATH=$(mdfind "kMDItemCFBundleIdentifier == 'com.rheatin.purah'" | head -n 1)
   cp -p "$APP_PATH/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift" Sources/<YourPluginTarget>/
   # 亦内置于 PurahUI 资源包内：
   # "$APP_PATH/Contents/Resources/Purah_PurahUI.bundle/Contents/Resources/Resources/PurahExternalPluginSDK.swift"
   ```
3. 位于 Purah 主仓库内时：
   `Sources/PurahUI/Resources/PurahExternalPluginSDK.swift`

> **铁律**：将 `PurahExternalPluginSDK.swift` 逐字原样拷入 `Sources/<YourPluginTarget>/PurahExternalPluginSDK.swift`，不得删改、裁剪或重新声明其中的结构体、桥接符号或触觉表面原语。

#### Step 2：配置零外部依赖的 `Package.swift`

外部原生插件编译为 Swift 6 `.dynamic` 动态库，仅链接 Apple 原生系统框架（`SwiftUI`、`AppKit`、`Foundation`、`Observation`）：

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
            dependencies: [] // 严禁引入 PurahCore 或 PurahUI 依赖
        )
    ]
)
```

独立仓库严禁 `import PurahCore` 或 `import PurahUI`。这两个模块仅供 Track 3 宿主内置插件在 `Sources/PurahUI/Plugins/BuiltIn/` 下使用。

---

## 1. 架构总览与核心设计原则

Purah 由三大解耦模块构成：
- **`PurahCore`**：基础数据模型（`PurahPluginManifest`、`PurahDeclarativeNode`）、人机工程学自动排版（`PurahWorkspaceStore.resolvedPhysicalLayout` 与 `SpringConstraintSolver`）、系统服务与独立存储（`ScopedPluginStorage`）。
- **`PurahUI`**：SwiftUI 视图体系、插件协议（`PurahPodPlugin`）、运行时上下文（`PurahPluginContext`）、主题引擎（`PurahThemePack` 与 `PurahSurfaceTokens`）、JavaScript 运行时（`JSPluginSandbox`、`JSPluginLoader`、`JSBackedPodPlugin`、`PurahDeclarativeViewRenderer`）与原生动态加载器（`PluginDynamicLoader`）。
- **`PurahApp`**：AppKit 窗口生命周期（`AmbientRailWindow`）、边缘监视器（`EdgeMouseMonitor`）与多屏协调器。

### 核心设计守则

1. **Swift 6 并发安全（Track 2 与 Track 3）**：所有 UI 与状态类型标注 `@MainActor`，跨任务载荷遵循 `Sendable`。
2. **宿主独占边轨与卡片外壳法则**：
   - **严禁插件自绘 8pt 边缘轨条**：屏幕边缘的 8pt 物理轨条（复合模式与分档芯片模式）100% 由宿主（`PurahUI`）绘制。插件通过数据模型描述轨条状态（Track 1 导出 `railBarState` 与 `steppedItems`，Track 2 导出 `purahRailBarStateJSON` 与 `purahSteppedItemsJSON`，Track 3 实现 `PurahRailBarDescriptor`）。
   - **严禁插件自绘卡片背景、顶栏或图钉/齿轮按钮**：抽屉外层背景（`.liquidDrawerBackground`）、贴轨形状、标题栏、图标块与右侧齿轮/图钉按钮（`PurahDrawerHeaderTools`）均由宿主绘制。插件只提供主体内容，并通过声明式描述（`headerAccessory` / `headerTrailingItems`）扩展顶栏。
   - **严禁绕过触觉主题引擎**：Track 1 输出 `PurahDeclarativeNode` JSON，由宿主经 `PurahSurfaceTokens` 原生渲染。Track 2 禁止使用 `.ultraThinMaterial`、`.regularMaterial`、`.thinMaterial`、`.thickMaterial`、`.glassEffect` 或私自堆叠外阴影，必须使用 `PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton`。
3. **宿主几何边界与最小高度不裁剪法则**：
   - 宿主会将清单中的 `minimumDrawerHeight` 钳制在 `>= 120.0` pt；`preferredDrawerHeight` 必须严格大于 `minimumDrawerHeight`（宿主保底 `+24.0` pt，绝不要设成相等）。
   - 宿主将插件主体严格限制在 `slotHeight` 扣除顶栏与内边距后的安全区域内。视图在 `minimumDrawerHeight` 下不能出现按钮截断或文字重叠。Track 2 普通变长列表与 `+N more` 总览建议直接返回纯 `VStack`（由 `PurahClampedPluginContainerView` 统一提供滚动），需要固定顶/底栏时可使用 `ScrollView(.vertical)`。
4. **物理共面等高法则**：单卡片抽屉从屏幕边缘滑出时，高度与母体轨条严格相等（`drawerHeight == barHeight`）。
5. **默认合并法则**：拆解始终为可选状态。除非插件核心形态本身就是多条并行芯片，否则省略 `defaultDecomposed` 或设为 `false`。用户在 Live Rail Sculptor（`⌃⌥E`）或设置中的切换由宿主持久化，永远优先于清单默认值。
6. **命名空间隔离持久化法则**：Track 1 通过 `purah.storage` 读写，底层自动隔离在 `ScopedPluginStorage`（键名前缀 `purah.plugin.<pluginId>.`）。Track 2 若使用 `UserDefaults.standard`，所有键名必须带 `purah.plugin.<pluginId>.` 前缀，大文件与缓存写入 `context.storageDirectoryPath`（`~/Library/Application Support/Purah/Plugins/<pluginId>/`）。

---

## 2. 插件元数据清单 (`PurahPluginManifest`)

每个插件必须提供静态清单：
- Track 1（JavaScript）：插件根目录下的 `manifest.json` 文件。
- Track 2（原生 Swift C-ABI）：由 `@_cdecl("purahPluginManifestJSON")` 返回的 UTF-8 JSON 字符串。
- Track 3（宿主内置）：实现 `nonisolated var manifest: PurahPluginManifest`。

```swift
public struct PurahPluginManifest: Identifiable, Codable, Sendable, Equatable {
    public let id: String                        // 唯一 ID（1~64 字符，仅限 A-Z a-z 0-9 . _ -，不得以 . 开头、不得包含 .. 或 /）
    public var displayName: String               // 界面显示名称
    public var systemIcon: String                // SF Symbols 图标名，如 "drop.fill"
    public var author: String                    // 作者或组织名
    public var version: String                   // 语义化版本号，如 "1.0.0"
    public var description: String               // 插件功能简述
    public var defaultEdge: MountEdge            // 默认吸附屏幕边缘："left" 或 "right"
    public var preferredZone: ZoneType           // 人体工学分区："glance"（上部速览）、"goldenAction"（中部黄金）、"quickFlick"（下部快弹）
    public var ergonomicWeight: Double           // 弹性排版权重，通常在 20.0 ~ 50.0 之间
    public var minLengthRatio: Double            // 沿屏幕全高最小预留比例，如 0.15
    public var defaultColorHex: String           // 品牌特征色十六进制，如 "#0A84FF"
    public var defaultDrawerWidth: Double        // 抽屉展开宽度（标准卡片推荐 260~320pt，终端等超宽工具可设 520pt）
    public var category: PluginFootprintCategory // "Lightweight" | "System Service" | "Heavy / Metal GPU"
    public var permissions: [PluginPermission]   // 所需系统权限数组
    public var website: String?                  // 可选主页 URL
    public var tags: [String]                    // 搜索与分类标签数组
    public var isCommunity: Bool                 // 第三方/社区插件设为 true
    public var downloadUrl: String?              // 可选下载地址
    public var minimumDrawerHeight: Double?      // 复合抽屉最小高度（宿主强制下限 >= 120.0pt）
    public var preferredDrawerHeight: Double?    // 复合抽屉悬停展开首选高度（必须 > minimumDrawerHeight，宿主保底 +24.0pt）
    public var defaultDecomposed: Bool?          // 是否默认以分档芯片模式启动（需同时导出 steppedItems / purahSteppedItemsJSON）
    public var pollingInterval: Double?          // 宿主代管定时轮询间隔（秒，需同时导出 onPollingTick / purahOnPollingTick）
    public var usesAI: Bool                      // 是否允许调用宿主 AI 助理（默认 false）
    public var supportsAlerts: Bool              // 是否会触发 Pod 边缘提醒（默认 false）
    public var alertStyle: PluginAlertStyle?     // 默认边缘提醒风格："breathingBeacon" | "sonarWave" | "subtleGlow"
    public var entry: String?                    // Track 1 可选相对入口脚本路径（如 "main.js" 或 "src/index.js"）
}
```

### 清单 JSON 字段与枚举速查表

| JSON 字段 | 类型 | 合法字符串值与约束 |
| :--- | :--- | :--- |
| `id` | `String` (**必填**) | `1...64` 字符，仅限 `A-Za-z0-9._-`，不得以 `.` 开头或含 `..`/`/`，不得与内置 ID（`vitals`, `scripts`, `terminal`, `notes`, `shelf`, `music`, `calendar`, `todo`, `clipboard`, `ai`）或已加载插件重名 |
| `displayName` | `String` (**必填**) | UI 展示名称 |
| `systemIcon` | `String` (**必填**) | 合法 SF Symbols 名称 |
| `author` | `String` (**必填**) | 作者或团队名 |
| `version` | `String` (**必填**) | 语义化版本号（如 `"1.0.0"`） |
| `description` | `String` (**必填**) | 一句话功能描述 |
| `defaultEdge` | `String` (**必填**) | `"left"` \| `"right"` |
| `preferredZone` | `String` (**必填**) | `"glance"` \| `"goldenAction"` \| `"quickFlick"` |
| `ergonomicWeight` | `Double` (**必填**) | 建议 `20.0 ... 50.0` |
| `minLengthRatio` | `Double` (**必填**) | 建议 `0.10 ... 0.25` |
| `defaultColorHex` | `String` (**必填**) | `"#RRGGBB"` |
| `defaultDrawerWidth` | `Double` (可选，默认 `260.0`) | 建议 `260.0 ... 520.0` |
| `category` | `String` (可选，默认 `"Lightweight"`) | `"Lightweight"` \| `"System Service"` \| `"Heavy / Metal GPU"` |
| `permissions` | `[String]` (可选，默认 `[]`) | `"Calendar"`, `"Reminders"`, `"Microphone"`, `"Apple Music"`, `"Shell Execution"`, `"Mach Telemetry"`, `"File System"`, `"Clipboard"`（未识别的未来权限名会自动归入 `unsupportedPermissions`，不会阻塞清单解码） |
| `tags` | `[String]` (可选，默认 `[]`) | 市场搜索与分类标签数组（如 `["Habit", "JavaScript"]`） |
| `isCommunity` | `Bool` (可选，默认 `false`) | 第三方或社区插件设为 `true` |
| `website` | `String?` (可选) | 插件主页或文档 URL |
| `downloadUrl` | `String?` (可选) | 可选发布包下载地址 |
| `minimumDrawerHeight` | `Double?` (可选，缺省 `120.0`) | 必须 `>= 120.0`（低于 120 会被宿主钳制到 `120.0`） |
| `preferredDrawerHeight` | `Double?` (可选，缺省 `max(min * 1.5, min + 24.0)`) | 必须严格大于 `minimumDrawerHeight`（建议 `>= minimumDrawerHeight + 60`，宿主保底 `+24.0`） |
| `defaultDecomposed` | `Bool?` (可选) | `true` \| `false`（缺省等价 `false`，即遵循默认合并法则） |
| `pollingInterval` | `Double?` (可选) | 宿主代管轮询周期（秒），需导出 `onPollingTick`（Track 1）或 `purahOnPollingTick`（Track 2）。低于 `1.0` 会被钳制到 `1.0` |
| `usesAI` | `Bool` (可选，默认 `false`) | Track 2 调用 `PurahHostBridge.shared.askAI` 前必须设为 `true` |
| `supportsAlerts` | `Bool` (可选，默认 `false`) | 声明后才会出现在设置的单 Pod 提醒通道列表中 |
| `alertStyle` | `String?` (可选) | `"breathingBeacon"` \| `"sonarWave"` \| `"subtleGlow"` |
| `entry` | `String?` (可选，仅 Track 1) | 插件目录内的相对入口脚本路径（如 `"main.js"` 或 `"src/index.js"`）。省略时 `JSPluginLoader` 依次查找 `main.js` 与 `index.js`。拒绝绝对路径、`..`、`\`、`~` 以及指向目录外的符号链接 |

---

## 3. Track 1：JavaScript 轻量插件开发指南

Track 1 插件运行在基于 Apple 原生 `JavaScriptCore` 构建的 `JSPluginSandbox` 中。每个插件拥有独立的 `JSVirtualMachine` 与 `JSContext`，全局变量与堆内存彼此完全隔离。

Track 1 不返回 HTML 或 CSS，而是返回符合 `PurahDeclarativeNode` 结构的普通 JavaScript 对象。`JSBackedPodPlugin` 解码节点树后交给 `PurahDeclarativeViewRenderer`，全部通过 `PurahSurfaceTokens` 与 `ThemeManager.shared.palette` 渲染为 100% 原生 SwiftUI 视图。所有内置主题（`Liquid Native`、`Sheikah Slate`、`Daylight Paper`、`Tactile Studio`）、Purah-Market 市场主题及自定义 `.purahtheme` 主题包均会自动生效，无需手写样式或主题分支。

### 3.1 目录结构

一个 Track 1 插件只需两个文件：

```text
MyHydrationPlugin/
├── manifest.json   # 必填：符合 PurahPluginManifest 规范的清单
└── main.js         # 入口脚本（也支持 index.js 或 manifest.entry 指定的相对路径）
```

`JSPluginLoader.isJSPluginDirectory(_:)` 将「包含 `manifest.json` 且不包含 `Package.swift`」的目录识别为 Track 1 插件。`JSPluginLoader.validatePackage(at:)` 会在加载边界执行以下校验：
- `manifest.json` 必须能解码为合法的 `PurahPluginManifest`。
- `manifest.id` 必须通过 `PurahPluginFileStorage.isValidPluginId(_:)`，且不能与内置插件或已加载插件重名。
- 若声明了 `manifest.entry`，路径必须位于插件目录内部，禁止以 `/` 或 `~` 开头，禁止包含 `\` 或 `..` 路径段。
- 禁止通过符号链接逃逸到插件目录外部。

### 3.2 最小可运行示例

完整实战范例（含分档芯片、行内操作按钮、总览去重、顶栏工具栏与声明式设置）请直接参考仓库中的 `Examples/PurahExampleJSPlugin/manifest.json` 与 `Examples/PurahExampleJSPlugin/main.js`。

最小 `manifest.json`：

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

最小 `main.js`：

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

`JSPluginSandbox` 按以下优先级解析导出函数：
1. `module.exports.<hookName>`（推荐）
2. `globalThis.purahPlugin.<hookName>`
3. 顶层全局 `function <hookName>(...)`

### 3.3 `purah.*` 宿主 API 全表

`JSPluginSandbox` 会自动向每个插件的 `JSContext` 注入 `purah` 与 `console` 全局对象：

| 宿主 API | 参数 | 返回值 | 行为说明 |
| :--- | :--- | :--- | :--- |
| `purah.storage.get(key)` | `key: string` | JSON 解析值、原始 `string` 或 `null` | 从 `ScopedPluginStorage`（`purah.plugin.<pluginId>.<key>`）读取；优先 `JSON.parse`，失败则回退原始字符串 |
| `purah.storage.set(key, value)` | `key: string`, `value: any` | `void` | 使用 `JSON.stringify` 写入 `ScopedPluginStorage`；传入 `null` 或 `undefined` 等价于删除该键 |
| `purah.storage.remove(key)` | `key: string` | `void` | 从 `ScopedPluginStorage` 删除指定键 |
| `purah.toast(message)` | `message: string` | `void` | 显示宿主轻提示 Toast |
| `purah.warning(message)` | `message: string` | `void` | 显示宿主告警 Toast |
| `purah.haptic(type)` | `type?: "alignment" \| "levelChange"` | `void` | 触发宿主触觉反馈（默认 `"alignment"`） |
| `purah.refresh()` | 无 | `void` | 递增 `JSBackedPodPlugin.renderRevision` 并失效布局缓存，立即重绘抽屉、顶栏与轨条 |
| `purah.openSettings()` | 无 | `void` | 打开该插件在 Purah 设置中的专属页面 |
| `purah.dismiss()` | 无 | `void` | 当 Pod 未被图钉固定时，关闭当前抽屉 |
| `purah.log(message)` | `message: string` | `void` | 通过 `DiagnosticLogger.shared` 在 `JSPlugin.<pluginId>` 分类下输出日志 |
| `console.log` / `warn` / `error` | `...args` | `void` | 将参数格式化后转发至 `DiagnosticLogger.shared`（`JSPlugin.<pluginId>`） |

**Track 1 JS 运行时边界说明**：
- **语言与单文件约束**：运行于 macOS 内置 `JavaScriptCore`（支持 ES6+/ES2020 语法、`Date`、`JSON`、`Math`、`globalThis`、`module.exports`）。运行时**不提供** CommonJS `require()` 模块加载器；多文件源码请先打包为单入口脚本，或直接写在 `main.js` 中。
- **同步离线沙箱**：所有钩子均为同步调用，不提供 `fetch`/`XMLHttpRequest`、`setTimeout`、`openURL`、`askAI` 或异步 `Promise` 钩子。需要联网或系统 API 的插件请使用 Track 2。
- **状态与存储生命周期**：`purah.storage` 在脚本顶层执行阶段与所有钩子中均可安全调用，读写均通过 `JSON.stringify`/`JSON.parse` 序列化任意可 JSON 化对象。模块顶层变量在同一次沙箱会话中跨钩子持久存在，直到点击 **Reload** 或卸载插件时随 `JSContext` 一同销毁。

### 3.4 导出钩子函数全表

钩子接收的 `ctx` 为对应 `PurahABIContextPayload` 的普通对象，带额外参数的钩子中额外参数排在 `ctx` 之前。`ctx` 常用字段与类型如下：
- `pluginId: string`、`edge: "left" | "right"`、`railWidth: number`、`slotHeight: number`、`drawerWidth: number`
- `isExpanded: boolean`、`isPinned: boolean`、`isDark: boolean`、`isDecomposed: boolean`
- `accentColorHex: string`、`primaryAccentHex: string`、`borderColorHex: string`、`paletteStyle: string`
- `storageDirectoryPath: string`、`visibleSubItemIds: string[]`（`+N more` 外部未折叠时为当前可见子项 ID 列表，可能为空数组）、`grantedPermissions: string[]`、`theme: object | null`

| 导出钩子名 | 签名 | 返回类型 | 用途与刷新行为 |
| :--- | :--- | :--- | :--- |
| `renderDrawer` | `(ctx)` | `PurahDeclarativeNode \| null` | 返回复合抽屉主体节点树，由 `PurahDeclarativeViewRenderer` 原生渲染；外层自动包裹 `PurahScrollableBody` |
| `onAction` | `(actionId, ctx)` | `void` | 统一接收 `renderDrawer`、`renderSteppedRowAccessory`、`renderSteppedBody` 与 `renderOverview` 中所有 `button`、`buttonRow` 和带 `actionId` 的 `progressRow` 点击；调用后宿主自动递增 `renderRevision` 并失效布局缓存 |
| `railBarState` | `(ctx)` | `PurahABIRailBarState \| null` | 描述复合模式 8pt 轨条状态（详见 3.5.1）；设置 `isAlerting: true` 可配合 `manifest.supportsAlerts` 触发边缘提醒 |
| `headerAccessory` | `(ctx)` | `PurahHeaderAccessoryDescriptor \| null` | 渲染标题右侧徽标或下拉菜单（详见 3.5.2）；返回 `null` 则隐藏 |
| `headerTrailingItems` | `(ctx)` | `PurahHeaderTrailingItem[]` | 在齿轮与图钉左侧添加 20x20pt 工具按钮或菜单（详见 3.5.3） |
| `onHeaderAction` | `(actionId, ctx)` | `void` | 响应 `headerTrailingItems` 按钮点击，以及 `headerAccessory` / `headerTrailingItems` 中 `menuOptions` 选项点击（传入对应项的 `id`）；调用后宿主自动刷新 |
| `steppedItems` | `(ctx)` | `PurahABISubItem[]` | 导出此钩子即启用分档芯片模式（详见 3.5.4）；将某子项 `state` 设为 `"alerting"` 同样可触发边缘提醒 |
| `decomposedPolicy` | `(ctx)` | `PurahABIDecomposedPolicy \| null` | 加载时读取一次，配置分档排版策略（详见 3.5.5） |
| `renderSteppedRowAccessory` | `(subItemId, ctx)` | `PurahDeclarativeNode \| null` | 分档单行芯片右侧的内联操作视图（位于齿轮/图钉左侧）；返回 `null` 表示该子项无行内配件 |
| `renderSteppedBody` | `(subItemId, ctx)` | `PurahDeclarativeNode \| null` | 芯片拉高至剩余主体高度 `>= 48pt` 时显示的渐进主体（外层自动包裹 `PurahScrollableBody`）；返回 `null` 则不显示主体，严禁重复绘制图标、标题或徽标 |
| `renderOverview` | `(ctx)` | `PurahDeclarativeNode \| null` | `+N more` 合并总览抽屉内容（外层自动包裹 `PurahScrollableBody`），必须排除 `ctx.visibleSubItemIds` 中的子项且不绘制第二个标题栏 |
| `settingsSchema` | `(ctx)` | `PurahPluginSettingSection[]` | 声明 Layer 2 原生设置卡片（详见 3.5.6，支持 7 种控件类型） |
| `onSettingChanged` | `(key, value, ctx)` | `void` | 声明式设置项变更回调，`key` 为 `item.id`，`value` 始终以字符串传入（`toggle` 为 `"true"`/`"false"`，`slider`/`stepper` 为数字字符串，`segmented`/`pills` 为选中的 `option.id`，`button` 为 `"pressed"`）。宿主**不会**自动代存设置值，插件必须写入 `purah.storage` 并在 `settingsSchema(ctx)` 中回显；调用后宿主自动刷新并重建窗口 |
| `onRailTap` | `(subItemId, ctx)` | `boolean` | 8pt 轨条点击回调（复合模式下 `subItemId` 为 `null`）。返回 `true` 抑制宿主默认展开与震动，返回 `false` 保留默认行为；调用后宿主自动刷新 |
| `onMount` | `()` | `void` | Pod 挂载到边轨时调用 |
| `onUnmount` | `()` | `void` | Pod 从边轨卸载时调用 |
| `onPollingTick` | `(ctx)` | `void` | 宿主代管定时回调，需在 `manifest.json` 声明 `pollingInterval > 0`（秒，`1.0` 为下限，普通指标建议 `>= 10.0`）。只要 Pod 处于启用状态，**即使抽屉收起也会按周期执行**，且每次执行后宿主自动递增 `renderRevision` |
| `dynamicBarColorHex` | `(ctx)` | `"#RRGGBB" \| null` | 动态覆盖轨条颜色；导出后自动启用 `usesAdaptiveTelemetryColor` |
| `dynamicAccentColorHex` | `(ctx)` | `"#RRGGBB" \| null` | 动态覆盖 Pod 强调色（未开启 Monochrome 且用户未手动自定义 Pod 颜色时生效） |

### 3.5 Track 1 非节点钩子完整 JSON 契约（权威参考）

所有 JSON 载荷均由宿主 Swift `Codable` 解码。字段名必须与下表完全一致（未知或拼写错误的必填字段会导致静默解码为 `nil` 或 `[]`）。

#### 3.5.1 `railBarState` (`PurahABIRailBarState`)

| 字段 | 类型 | 必填 | 说明 |
| :--- | :--- | :--- | :--- |
| `style` | `"solid" \| "gauge" \| "segmented"` | 可选（默认 `"solid"`） | `"solid"` 为实心条；`"gauge"` / `"segmented"`（或提供 `ratio`/`segments` 时）渲染量表填充条 |
| `ratio` | `number` (`0.0...1.0`) | 可选 | 单段量表填充比例（与 `segments` 二选一） |
| `segments` | `Array<{ id: string, ratio: number, colorHex?: string, isAlerting?: boolean }>` | 可选 | 多段量表；省略 `colorHex` 时自动使用主题色 |
| `colorHex` | `"#RRGGBB"` | 可选 | 省略以遵循当前主题强调色 |
| `hasContent` | `boolean` | 可选（默认 `true`） | `"solid"` 模式下控制实心/空心指示 |
| `isGradient` | `boolean` | 可选（默认 `false`） | `"solid"` 模式下是否启用渐变填充 |
| `isAlerting` | `boolean` | 可选（默认 `false`） | 设为 `true` 时配合 `manifest.supportsAlerts` 触发边缘提醒 |
| `minimumVisibleFill` | `number` | 可选（默认 `4.0`） | 最小可见填充高度（pt） |
| `accessibilityValueLabel` | `string` | 可选 | VoiceOver 播报值（如 `"2 of 8 cups"`） |

#### 3.5.2 `headerAccessory` (`PurahHeaderAccessoryDescriptor`) 与 `menuOptions` (`PurahHeaderMenuOption`)

无 `menuOptions` 时渲染为纯展示徽标（不可点击）；提供 `menuOptions` 后渲染为下拉菜单，点击菜单项会以该项的 `id` 调用 `onHeaderAction(option.id, ctx)`。返回 `null` 可隐藏徽标。

- 顶层字段：`text: string`（**必填**，建议 `<= 10` 字符）、`systemIcon?: string`、`colorHex?: string`、`isSelected?: boolean`（默认 `false`）、`isEmphasized?: boolean`（默认 `false`）、`menuOptions?: PurahHeaderMenuOption[]`。
- **`PurahHeaderMenuOption` 精确字段**（注意是 `isDisabled`，**不是** `isDestructive`）：
  `{ id: string, title: string, systemIcon?: string, isSelected?: boolean, isDisabled?: boolean }`。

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

每项字段：`id: string`（**必填**）、`systemIcon: string`（**必填**）、`help: string`（**必填**，悬停提示）、`colorHex?: string`、`isActive?: boolean`（默认 `false`）、`isEmphasized?: boolean`（默认 `false`）、`isDestructive?: boolean`（默认 `false`）、`menuOptions?: PurahHeaderMenuOption[]`。未传 `menuOptions` 时点击按钮以 `item.id` 调用 `onHeaderAction`；传入 `menuOptions` 时点击菜单项以 `option.id` 调用 `onHeaderAction`。

#### 3.5.4 `steppedItems` (`PurahABISubItem[]`)

| 字段 | 类型 | 必填 | 默认值与行为说明 |
| :--- | :--- | :--- | :--- |
| `id` | `string` | **必填** | 子项唯一 ID（如 `"com.example.js.focus-classic"`），也是 `renderSteppedRowAccessory`/`renderSteppedBody` 收到的 `subItemId` |
| `title` | `string` | **必填** | 芯片主标题 |
| `subtitle` | `string` | 可选 | 副标题（紧凑展示在标题下方） |
| `systemIcon` | `string` | 可选 | 默认 `"circle.fill"` |
| `badge` | `string` | 可选 | 标准芯片右侧短徽标（如 `"3/8"`） |
| `state` | `"normal" \| "ongoing" \| "alerting" \| "inactive" \| "running"` | 可选 | 默认 `"normal"`；`"alerting"` 可触发边缘提醒 |
| `gaugeRatio` | `number` (`0.0...1.0`) | 可选 | 芯片左侧轨条量表比例；当 `showsRowFill: true` 且 `gaugeStyle: "solid"` 时，也决定芯片行背景进度带宽 |
| `gaugeStyle` | `"solid" \| "segmented" \| "wave" \| "none"` | 可选 | 默认 `"none"`；传 `"solid"` 启用量表与行填充 |
| `gaugeValue` | `string` | 可选 | 量表模式芯片右侧显示的等宽实时读数（如 `"25:00"`、`"75%"`），仅在 `showsRowFill: true && gaugeStyle: "solid"` 时渲染 |
| `showsRowFill` | `boolean` | 可选 | 默认 `false`；设为 `true` 且 `gaugeStyle: "solid"` 时启用类似硬件监控的横向背景填充行样式 |
| `tintColorHex` | `"#RRGGBB"` | 可选 | **建议省略**，省略后自动继承主题色，避免切主题时色彩脱节 |
| `isPinned` | `boolean` | 可选 | 默认 `false`；宿主图钉状态由用户控制，通常省略 |

#### 3.5.5 `decomposedPolicy` (`PurahABIDecomposedPolicy`)

五个字段均可配置（缺省使用宿主 `.calendarDefault` 策略）：
- `maxRailItems: number`（**必填**，如 `3` 或 `4`，超过此数量的子项会被折叠进 `+N more`）
- `minChipHeight: number`（**必填**，单芯片最小高度 pt，推荐 `36...56`）
- `maxChipHeight: number`（**必填**，单芯片最大高度 pt，推荐 `160...185`）
- `spacing: number`（**必填**，芯片间距 pt，推荐 `2.5`）
- `overflowStrategy?: "smartFold" | "truncate" | "compactScale"`（默认 `"smartFold"`，自动生成 `+N more` 芯片）

#### 3.5.6 `settingsSchema` (`PurahPluginSettingSection[]`)（Layer 2 设置页完整契约）

`settingsSchema(ctx)` 返回分区数组 `PurahPluginSettingSection[]`：
- **分区字段**：`id: string`（**必填**）、`title: string`（**必填**）、`subtitle?: string`、`icon?: string`（默认 `"gearshape.fill"`）、`iconColorHex?: string`、`items: PurahPluginSettingItem[]`（默认 `[]`）。
- **设置项通用字段**：`id: string`（**必填**，即 `onSettingChanged` 的 `key`，**注意不是 `key`**）、`title: string`（**必填**）、`subtitle?: string`、`type: string`（**必填**）。
- **7 种 `type` 对应的精确值字段**（必须使用对应类型的字段名，不能统一写成 `value`）：

| `type` | 必填/专用字段 | 选项与边界字段 | `onSettingChanged(key, value, ctx)` 收到的 `value` |
| :--- | :--- | :--- | :--- |
| `"toggle"` | `boolValue: boolean` | 无 | `"true"` 或 `"false"` |
| `"segmented"` | `stringValue: string`、`options: [{ id, title }]` | 选项字段必须为 `id` 与 `title`（**不是** `value`/`label`） | 选中的 `option.id` |
| `"pills"` | `stringValue: string`、`options: [{ id, title }]` | 可选 `badgeText: string` | 选中的 `option.id` |
| `"slider"` | `doubleValue: number` | `minValue: number`（默认 `0`）、`maxValue: number`（默认 `100`）、`step: number`（默认 `1`）、`badgeText?: string` | 数值字符串（如 `"25.0"`） |
| `"stepper"` | `doubleValue: number` | `minValue: number`（默认 `0`）、`maxValue: number`（默认 `10000`）、`step: number`（默认 `1`）、`badgeText?: string` | 数值字符串（如 `"6.0"`） |
| `"button"` | `buttonTitle?: string`（默认取 `title`） | `systemIcon?: string`、`role?: "default" \| "accent" \| "destructive"` | `"pressed"` |
| `"info"` | `stringValue: string`（右侧只读文本） | `systemIcon?: string` | 无（只读） |

完整 7 控件示例：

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

### 3.6 `PurahDeclarativeNode` JSON 节点规范全表

每个节点必须包含扁平的 `"type"` 字段。未知类型或缺失必填字段会在边界静默返回 `nil`（fail-closed），不会破坏 SwiftUI 视图状态。

| `type` | 必填字段 | 可选字段与合法值 | 宿主原生渲染行为 |
| :--- | :--- | :--- | :--- |
| `"vstack"` | `children: [Node]` | `spacing: number`（默认 `8`）、`alignment: "leading" \| "center" \| "trailing"`（默认 `"leading"`） | 垂直 SwiftUI `VStack` |
| `"hstack"` | `children: [Node]` | `spacing: number`（默认 `8`）、`alignment: "top" \| "center" \| "bottom"`（默认 `"center"`） | 水平 SwiftUI `HStack` |
| `"card"` | `children: [Node]` | `title: string`、`subtitle: string` | 宿主原生 `.liquidCardBackground()` 卡片，自动继承主题材质纹理、顶部高光、内外阴影栈、多通道描边与定制主题装饰（如 Sheikah 符文） |
| `"text"` | `text: string` | `style: "title" \| "headline" \| "body" \| "caption" \| "mono" \| "metric"`（默认 `"body"`）、`tone: "accent" \| "success" \| "warning" \| "danger" \| "neutral"`、`colorHex: "#RRGGBB"`、`lineLimit: integer` | 主题适配字体（`tokens.displayFont` / `bodyFont` / `monoFont`）与自适应对比度墨色 |
| `"badge"` | `text: string` | `tone`、`colorHex: "#RRGGBB"` | 按深浅模式与主题边框宽度自动适配的胶囊徽标 |
| `"metricRing"` | `value: string`、`progress: number`（`0.0..1.0`） | `unit: string`、`subtitle: string`、`rightTitle: string`、`rightSubtitle: string`、`tone`、`colorHex: "#RRGGBB"` | 46pt 渐变进度环（随 `tokens.glowEnabled` 自动开关辉光）配右侧等宽数值与状态标签 |
| `"barChart"` | `bars: [{ id, label, ratio, isHighlighted?, tone?, colorHex? }]` | `height: number`（默认 `36`，下限 `24`） | 置于 `.purahRecessedWell()` 下沉凹槽内的等宽渐变柱状图与等宽轴标签 |
| `"progressRow"` | `title: string`、`progress: number`（`0.0..1.0`） | `subtitle: string`、`trailing: string`、`tone`、`colorHex: "#RRGGBB"`、`actionId: string` | 带 `.purahRecessedWell()` 凹槽轨道的水平进度行；填写 `actionId` 时自动以 `.liquidCardBackground()` 渲染为可点击卡片并派发 `onAction(actionId, ctx)` |
| `"button"` | `id: string`、`title: string` | `systemIcon: string`、`subtitle: string`、`style: "standard" \| "accent" \| "destructive" \| "ghost"`（默认 `"standard"`）、`tone`、`colorHex: "#RRGGBB"`、`help: string` | `standard` / `accent` / `destructive` 使用宿主 `TactileKeycapButtonStyle` 键帽材质与按压动力学；点击派发 `onAction(id, ctx)` |
| `"buttonRow"` | `items: [{ id, title, systemIcon?, subtitle?, style?, tone?, colorHex?, help? }]` | 无 | 等宽水平键帽按钮行（间距 6pt，文字自动防截断） |
| `"divider"` | 无 | 无 | 使用 `tokens.hairlineBorder` 与 `tokens.geometry.borderWidth` 的细分割线 |
| `"spacer"` | 无 | `minLength: number` | SwiftUI `Spacer(minLength:)` |

**节点渲染细节补充**：
- **纯图标按钮**：`button` 允许传 `title: ""` 并搭配 `systemIcon` 与 `help`，适合用在 `renderSteppedRowAccessory` 的紧凑行内操作位。
- **`metricRing` 排版**：左侧 46pt 环内显示 `value` 与 `unit`；右侧自上而下依次显示 `rightTitle`、`rightSubtitle`（等宽字体）与 `subtitle`（主题自适应强调色）。
- **宽度与数值钳制**：`barChart.bars[].ratio` 会自动钳制到 `0.0...1.0`，`260~300pt` 抽屉内建议 `5~7` 根柱条；`buttonRow` 建议 `2~3` 个按钮；`text` 省略 `lineLimit` 时自动多行换行。
- **无内联文本输入**：Track 1 v1 不包含文本输入框节点；参数配置请使用 `settingsSchema`，需要自由文本输入或富文本编辑请使用 Track 2。

### 3.6.1 组件覆盖边界与扩展策略

Track 1 是一套**稳定的语义化子集**，不是完整 UI 框架。当前 12 个节点覆盖卡片、文本、徽标、指标环、柱状图、进度行、按钮、按钮行、分隔线与间距；列表行、分区标题、空状态、图标按钮、开关、选择器、滑块、文本框、网格和图片尚未成为声明式节点。

这不是缺陷，而是边界：

1. **Track 1 保持小而稳定**。只有当至少两个真实插件需要同一种语义组件，且它能被宿主安全地主题化时，才新增节点。不要为了“以后可能用到”预建一套与 SwiftUI 平行的控件树。
2. **Track 2 是任意布局的逃生舱**。外部 Swift 插件可以直接写 SwiftUI，读取 `context.theme` 的语义令牌，并使用 `PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton` 与设置行组件。新布局不需要改宿主，只要不硬编码主题 ID 或固定颜色。
3. **组件必须接受主题令牌**。新增的插件侧组件必须把 `PurahExternalThemeTokens` 作为可选输入，颜色、字体设计、圆角、描边和控件强调色都从令牌解析；系统 `.accentColor`、`.red`、`.primary` 只能作为旧宿主或缺失主题时的兜底。
4. **未来主题不需要逐个适配组件**。主题只提供 `PurahSurfaceTokens` / `surfaceSpec` 与语义令牌；组件消费这些令牌，因此新主题自动生效。真正需要额外适配的，是组件绕过了令牌、写死了材质或颜色。

### 3.7 高度预算、滚动契约与主题自适应守则（必读）

1. **共面高度与强制可滚动契约（复合态、分档态与 `+N more` 总览）**：
   - Purah 严格执行共面滑动法则（`drawerHeight == barHeight`），超出抽屉高度的区域会被宿主卡片边界裁切。
   - 对 Track 1 JS 插件，宿主已自动使用 `PurahScrollableBody`（隐藏式系统滚条、按内容尺寸回弹、不抢占焦点）包裹 `renderDrawer`、`renderSteppedBody` 与 `renderOverview`（`+N more` 总览）；内联行组件 `renderSteppedRowAccessory` 不包裹滚动容器。
   - 即便宿主提供纵向滚动兜底，作者仍应将核心展示与高频操作控制在 `minimumDrawerHeight`（约 `170~220pt`）内一屏可见，避免把主按钮推到默认首屏以下。
2. **顶栏宽度预算（杜绝标题被截断为 `...`）**：
   - 抽屉宽度通常为 `260~300pt`，宿主右侧固定占用齿轮与图钉按钮。
   - 保持 `manifest.displayName <= 14` 字符、`headerAccessory.text <= 10` 字符、`headerTrailingItems` 不超过 `1~2` 个高频图标按钮。
3. **主题优先配色与材质纪律（禁止硬编码主色调）**：
   - **不要**在 `metricRing`、`barChart`、`button`、`progressRow` 或 `steppedItems[].tintColorHex` 上硬编码固定十六进制颜色（如 `#0A84FF`），否则用户切换 **Liquid Native / Sheikah Slate / Daylight Paper / Tactile Studio** 或自定义主题包时，抽屉内部会停留在违和的静态色块。
   - 省略颜色字段即可自动跟随当前主题的 `tokens.primaryAccent`（当用户在设置中自定义 Pod 颜色或开启 Monochrome 时也会自动联动）；需要区分语义状态时统一使用 `tone`（`"accent"` / `"success"` / `"warning"` / `"danger"` / `"neutral"`），仅在表达外部数据固有分类（如用户日历色标）时才传入 `colorHex`。
   - 用 `card` 组织核心信息区块，让宿主 `.liquidCardBackground()`、`TactileKeycapButtonStyle` 与 `.purahRecessedWell()` 统一呈现各主题的纸张肌理、玻璃高光、符文描边与键帽阴影。

### 3.8 崩溃隔离与零重启热重载

- **运行时错误边界**：任意钩子抛出未捕获异常时，`JSPluginSandbox` 会将错误信息与行号记录到 `lastError`，并将 `runtimeState` 切换为 `.error(message)`。`PurahDeclarativeViewRenderer` 在抽屉内渲染 **Plugin Runtime Error** 卡片与 **Retry** 按钮（初始加载时的语法或启动异常需点击 **Reload** 重新加载后清除）。
- **零重启热重载**：修改磁盘上的 `main.js` 或 `manifest.json` 后，在 **Market (Plugins)** 的已安装卡片上点击 **Reload**（或再次通过 **Dev: Load Package...** 选中同一目录）。`JSPluginLoader.reloadPlugin` 会卸载旧 Pod、调用旧 `JSPluginSandbox.invalidate()` 释放 `JSContext` 与 `JSVirtualMachine`，并在同一进程内重新读取文件并挂载新实例。

---

## 4. Track 2：外部插件 ABI v1 触觉表面与多主题自动适配指南（核心必读）

Purah 默认内置 **4 套官方主题**（另有官方示例主题 `obsidian-mono` 托管于 [`Purah-Market`](https://github.com/rheatin/Purah-Market)），同时支持用户导入自定义 **`.purahtheme` / `.purahtheme/`** 主题包：

| 主题 ID (`themeId`) | 来源 | 材质预设 (`materialPreset`) | 边框风格 (`borderStyle`) | 表面物理特征 |
| :--- | :--- | :--- | :--- | :--- |
| `liquid-native` (Liquid Native) | 内置 | `liquidGlass` | `refractiveDoubleRim` | 折射双高光玻璃边缘、通透 HUD 背景 (`hudGlass`) |
| `sheikah-slate` (Sheikah Slate) | 内置 | `slateNeon` | `runeAccent` | 蚀刻石板纹、青金石符文内描边、微光导管 (`etchedSlate`) |
| `daylight-paper` (Daylight Paper) | 内置 | `mattePaper` | `bevelTactile` | 棉纸肌理、温润白昼斜切压印、纸质书签边缘 (`cottonPaper`) |
| `tactile-studio` (Tactile Studio) | 内置 | `neumorphicSoft` | `neumorphicExtruded` | 无裁剪新拟态双侧座影、按压内凹枕垫质感 (`ceramicMatte`) |
| `obsidian-mono` (Obsidian Mono) | Purah-Market 示例 | `frostedTonal` | `razorHairline` | CNC 阳极氧化金属微粒、锐利细线倒角 (`anodizedMetal`) |

### 零分支自动适配原则 (Zero Theme-Branch Rule)
第三方插件**绝不应该**写 `if themeId == "sheikah-slate" { ... } else if ...` 之类的硬编码主题分支！原因如下：
1. 宿主已经 100% 接管了**抽屉外层背景（`.liquidDrawerBackground`）**、**8pt 边缘轨条**与**抽屉顶栏**。
2. 对于抽屉主体内部，插件只需要通过 `PurahExternalPluginSDK.swift` 提供的 **3 个空间语义原语** 来表达「凸起 (`+Z`)」、「凹陷 (`-Z`)」、「按键 (`Keycap`)」，并读取 `context.theme` (`PurahExternalThemeTokens`) 中的语义化颜色与字体令牌，就能**零修改自动适配全部内置主题、Purah-Market 市场主题及所有未来 `.purahtheme` / `.purahtheme/` 主题包**！

### 4.1 SDK 三大触觉表面原语

1. **凸起信息卡 (`+Z`) — `PurahExternalElevatedCard`**
   ```swift
   PurahExternalElevatedCard(context: session.context, cornerRadius: nil) {
       // 卡片内部内容（自动带 10pt 内边距）
   }
   ```
   - 完全由参数化 `theme?.resolvedSurfaceSpec` 驱动：自动渲染顶光高光坡度 (`topLightSheenStrength` / `sheenSpecularCrispness`)、多层外阴影栈 (`PurahExternalSeatedShadowStackBackground`)、多层内阴影栈 (`PurahExternalInnerShadowStackOverlay`) 与多通道描边栈 (`PurahExternalStrokeStackOverlay`)，无需任何针对具体主题 ID 的硬编码分支。
   - `cornerRadius` 传 `nil` 时自动跟随 `theme?.cardRadius`（默认 `10`）。

2. **下沉输入/搜索井 (`-Z`) — `PurahExternalRecessedField`**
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
   - 完全由 `resolvedSurfaceSpec` 驱动：根据 `recessedFillStyle` (`darkenedCutout` / `tintedSameSurface`)、`wellInnerShadows`、`wellStrokes` 与聚焦态 `primaryAccent` 自动渲染对应主题的凹槽深度、内描边与高光沿。

3. **物理键帽按钮 (`Keycap`) — `PurahExternalTactileButton`**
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
   - 自动使用 `theme?.controlElevatedFill`、`theme?.controlRadius` 与 `resolvedSurfaceSpec.kinematics`（按压缩放/位移、悬停描边增强、多层按键阴影与描边栈），并自动尊重系统 `accessibilityReduceMotion` 开关。

### 4.2 `PurahExternalThemeTokens` 与 `PurahExternalContext` 精确签名

以下定义**逐字对应** `PurahExternalPluginSDK.swift`（ABI v1）：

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
    // 表面物理与触觉令牌
    /// `"hudGlass" | "frostedMaterial" | "opaqueMatte"`
    public let backdropMode: String?
    /// `"none" | "anodizedMetal" | "cottonPaper" | "etchedSlate" | "ceramicMatte"`
    public let grainKind: String?
    public let grainIntensity: Double?
    public let topLightSheenStrength: Double?
    public let elevatedSpecularStrength: Double?
    public let elevatedBottomShadowStrength: Double?
    public let recessedInnerShadowStrength: Double?
    /// `"glassSheath" | "machinedMetal" | "etchedRunes" | "paperBookmark" | "moldedSilicone"`
    public let railFinish: String?
    public let specularBorderHex: String?
    public let specularBorderOpacity: Double?
    public let controlElevatedFillHex: String?
    public let controlElevatedFillOpacity: Double?
    // 正交参数化表面规范
    public let surfaceSpec: PurahExternalSurfaceSpec?

    // SDK 开箱提供的语义便捷属性：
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
    /// 生成此载荷的宿主 ABI 代际
    public let hostABIVersion: String
    /// 宿主实际实现的能力名列表
    public let capabilities: [String]
    public let edge: String            // "left" or "right"
    public let railWidth: Double
    public let slotHeight: Double
    public let drawerWidth: Double
    public let isExpanded: Bool
    public let isPinned: Bool
    public let isDark: Bool
    public let accentColorHex: String
    public let storageDirectoryPath: String
    /// 轨条当前正在显示的子项 id（`+N more` 总览视图必须排除这些 id，避免重复显示）
    public let visibleSubItemIds: [String]
    /// 当前是否处于分档芯片 (Stepped Chips) 模式
    public let isDecomposed: Bool
    public let paletteStyle: String
    public let primaryAccentHex: String
    public let borderColorHex: String
    /// 清单声明且用户已授予的权限列表
    public let grantedPermissions: [String]
    /// 完整主题、物理材质与正交表面规范令牌
    public let theme: PurahExternalThemeTokens?

    public static func decode(from cString: UnsafePointer<CChar>) -> PurahExternalContext?
}
```

两个新字段都带默认值（`"1"` 与 `[]`），旧宿主写入的载荷仍可解码。请把
`capabilities` 当作权威能力列表，`hostABIVersion` 只用于诊断与粗粒度回退。

### 4.3 核心实时响应模式：`purahUpdateContext` + `@Observable` 会话容器（必学！）

宿主在以下时刻不会销毁重建你的 `NSHostingView`，而是通过 `@_cdecl("purahUpdateContext")` 将最新 `PurahExternalContext` 推入已有视图：
- 用户在设置里**实时切换主题**（内置或市场/自定义主题）或切换**浅色/深色外观**；
- 用户修改插件强调色；
- 抽屉展开/收起 (`isExpanded`)、图钉固定/取消 (`isPinned`)、或轨条高度/宽度改变 (`slotHeight` / `drawerWidth`)。

如果你只在 `purahCreateDrawerViewWithContext` 时解码一次 `context`，抽屉打开期间切换主题将会**毫无反应**！正确做法是为每个 `NSHostingView` 绑定一个弱键控的 `@Observable` 会话对象：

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

    // 使用 weakToStrongObjects：当宿主销毁 NSHostingView 时，条目自动释放，零内存泄漏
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
        // ⚠️ 必须使用 takeUnretainedValue()，严禁 takeRetainedValue()！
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

只要你的 `MyDrawerView` 通过 `session.context` 读取 `PurahExternalElevatedCard(context: session.context)` 与 `session.context?.theme`，任何主题切换都会在**同一帧内**完成重绘！

---

## 5. Track 2：完整 C-ABI 符号规范与 JSON 契约

### 5.0 ABI 代际与能力协商

ABI 版本号是**主代际**，不是 App 版本。只有当改动会破坏既有插件时才会进位。当前 Purah 仅维护纯净的 **ABI v1**（`PurahPluginABI.current = "1"`，`supportedMajorVersions = 1...1`）。

插件**必须**导出 `purahPluginABIVersion` 并返回 `"1"`（例如直接调用 `PurahExternalPluginABI.abiVersion()`）。缺失该符号、返回空串、或声明的主版本超出 `1...1`（例如 `"0"`、`"2"` 或非数字字符串）都会在 `dlopen` 阶段被直接拒绝，不会按不兼容的函数表调用。

**按能力分支，不要按版本号分支。** 上下文携带 `hostABIVersion` 与 `capabilities`。未来宿主新增能力时无需进位 ABI 主版本，因此请始终通过能力名判断是否支持：

```swift
guard PurahExternalPluginABI.host(context, supports: "context.themeTokens") else {
    return fallbackDrawer
}
```

宿主公布 22 项能力名：`context.live`、`context.themeTokens`、
`context.grantedPermissions`、`drawer.composite`、`drawer.stepped`、
`drawer.overview`、`header.accessory`、`header.trailing`、
`settings.schema`、`rail.state`、`rail.dynamicColor`、`rail.activity`、`rail.refresh`、`polling.hostTimer`、
`ai.ask`、`ai.context`、`ai.actions`、`alerts.edge`、`alerts.pod`、`contextMenu.custom`、`handoff.receive`、`handoff.send`。唯一权威列表在 `PurahPluginABI.capabilities`；
SDK 中的 `PurahExternalPluginABI.capabilities` 只是编译期词表。

### 5.1 C-ABI 导出符号全表（`PluginDynamicLoader` 通过 `dlsym` 发现）

| C-ABI 导出符号名 | 函数签名 | 必须 / 可选 | 作用与调度时机 |
| :--- | :--- | :--- | :--- |
| `purahPluginManifestJSON` | `() -> UnsafePointer<CChar>` | **必须** | 导出插件静态 JSON 清单元数据 |
| `purahPluginABIVersion` | `() -> UnsafePointer<CChar>` | **必须** | 返回当前 C-ABI 主版本号 `"1"`（缺失或不匹配将拒绝加载） |
| `purahSetHostActionBridge` | `(PurahABIHostActionCallback) -> Void` | **推荐** | 宿主注入动作回调派发器（已内置于 `PurahExternalPluginSDK.swift`，无需重复定义） |
| `purahCreateDrawerViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | **必须** | 接收上下文 JSON，返回复合抽屉纯主体视图的 retained `NSHostingView` 指针 |
| `purahUpdateContext` | `(UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void` | **强烈推荐** | 向已创建的视图推送最新 `PurahExternalContext`（实现主题、钉住、尺寸实时响应） |
| `purahRailBarStateJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 推荐 | 返回 `PurahExternalRailBarState` JSON（复合模式 8pt 边缘轨条状态：`"solid"` / `"gauge"` / `"segmented"`） |
| `purahHeaderAccessoryJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `PurahExternalHeaderAccessory` JSON（位于顶栏标题旁的徽标或下拉菜单） |
| `purahHeaderTrailingItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `[PurahExternalHeaderTrailingItem]` JSON（位于齿轮/图钉左侧的标准 20×20pt 工具按钮或菜单） |
| `purahOnHeaderAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | 可选 | `(contextJSON, actionIdPtr)` — 响应顶栏下拉菜单项或工具按钮点击 |
| `purahSettingsSchemaJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | **推荐** | 返回 `[PurahExternalSettingSection]` JSON，宿主原生合成 Layer 2 设置卡片 |
| `purahOnSettingChanged` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | **推荐** | `(contextJSON, key, value)` — 声明式设置项变更回调 |
| `purahCreateSettingsViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | 可选 | 自定义 Layer 3 设置视图工厂（使用 `PurahExternalSettingsCard` 等 SDK 组件） |
| `purahSteppedItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `[PurahExternalSubItem]` JSON；导出即启用分档 (Stepped Chips) 模式 |
| `purahDecomposedPolicyJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `PurahExternalDecomposedPolicy` JSON（加载时读取一次） |
| `purahCreateSteppedRowAccessoryWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | 可选 | `(contextJSON, subItemId)` → 分档单行卡片右侧内联操作视图（齿轮/图钉左侧）；未知 id 返回 `nil` |
| `purahCreateSteppedDrawerContentWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | 可选 | `(contextJSON, subItemId)` → 仅在芯片拉高（`bodyHeight >= 48pt`）时渲染于单行下方的渐进主体；未知 id 返回 `nil` |
| `purahCreateOverviewDrawerContentWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | 可选 | `+N more` 合并总览抽屉的纯列表内容（严禁自绘第二个顶栏，必须过滤 `context.visibleSubItemIds`） |
| `purahOnRailBarTapWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32` | 可选 | `(contextJSON, subItemId)` 点击回调；返回非零 (`1`) 抑制宿主默认展开与震动，返回 `0` 走默认逻辑 |
| `purahOnMount` / `purahOnUnmount` | `() -> Void` | 可选 | Pod 挂载/卸载生命周期回调 |
| `purahDynamicBarColorHex` / `purahDynamicAccentColorHex` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `"#RRGGBB"` 覆盖动态轨条色或强调色（空串或 `nil` 回退清单颜色） |
| `purahActivityState` | `() -> UnsafePointer<CChar>?` | 可选 | 返回 `"idle"` 或 `"working"`（`"working"` 时宿主绘制边缘轨条扫光并抑制冲突告警） |
| `purahContextMenuItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `[PurahExternalMenuItem]` JSON，向宿主主题化右键菜单注入插件动作 |
| `purahOnContextMenuAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | 可选 | `(contextJSON, actionId)` — 接收右键菜单（或 `showContextMenu` 桥接调用）被点击的条目 ID |
| `purahAcknowledgeAllAlerts` | `() -> Void` | 可选 | 用户在轨条上确认/消除本插件告警时的通知回调 |
| `purahOnPollingTick` | `(UnsafePointer<CChar>) -> Void` | 可选 | 宿主代管定时回调（配合清单 `pollingInterval` 使用；禁止插件私自创建 `Timer`） |
| `purahHandleAIResponse` | `(UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void` | 可选 | `(requestId, answer, error)` — 接收 `PurahHostBridge.shared.askAI` 的异步回复 |
| `purahGetAIContext` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `PurahExternalAIContextContribution` JSON，向 AI 个人助手贡献本插件实时只读上下文（JS 插件对应导出 `getAIContext(ctx)`） |
| `purahGetAIActions` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `[PurahExternalAIActionDescriptor]` JSON，声明本插件可供 AI 提议并经用户审批执行的动作（JS 插件对应导出 `getAIActions(ctx)`） |
| `purahExecuteAIAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | `(contextJSON, actionId, parametersJSON)` — 执行用户确认后的插件 AI 动作并返回 `PurahExternalAIActionExecutionResult` JSON（JS 插件对应导出 `executeAIAction(actionId, params, ctx)`） |
| `purahHandoffTargetsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `[PurahExternalHandoffTarget]` JSON，声明本插件可接收的跨模块联动目标（自动接入右键「发送到…」与边缘轨条拖放） |
| `purahReceiveHandoff` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32` | 可选 | `(contextJSON, targetId, payloadJSON)` — 接收跨模块联动载荷；返回非零 (`1`) 表示已处理 |
| `purahRenderDeclarativeTreeJSON` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>?) -> UnsafePointer<CChar>?` | 可选 | `(contextJSON, surface, subItemId?)` — 进程外托管 (`PurahPluginHost`) 声明式视图树入口，返回 `PurahExternalDeclarativeNode` JSON |
| `purahRenderDrawerJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | `(contextJSON)` — 进程外托管简化抽屉声明式视图入口，返回 `PurahExternalDeclarativeNode` JSON |
| `purahOnDeclarativeAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | 可选 | `(contextJSON, actionId, payloadJSON)` — 接收进程外声明式交互节点（按钮、开关、滑块、文本输入等）触发的动作 |

> **宿主独占外壳规则**：轨条、顶栏配件与顶栏工具均由宿主统一绘制，插件只返回 JSON 描述（`purahRailBarStateJSON`、`purahHeaderAccessoryJSON`、`purahHeaderTrailingItemsJSON`），不要尝试导出自定义轨条或顶栏视图工厂。

> **加载与信任边界**：插件以 `RTLD_LOCAL` 打开，不能把符号发布到宿主的全局
> 命名空间，也不能插桩另一个插件。宿主动作桥会拒绝本进程未加载的
> `pluginId`，因此动态库无法驱动内置 Pod 或其他插件的 Pod。内置 Pod 拥有的
> ID（`vitals`、`scripts`、`terminal`、`notes`、`shelf`、`music`、`calendar`、
> `todo`、`clipboard`、`ai`）在安装阶段直接拒绝。

> ⚠️ **C 字符串与视图指针内存安全铁律**：
> 1. 凡是返回静态 C 字符串（如 ABI 版本、清单 JSON、固定色值）的函数，请使用 Swift 6 线程安全的 `PurahCStringPool.internStatic(_:)`；返回动态 JSON 的函数请使用 `.toCString()` / `.encodeListToCString(...)`（底层由 `PurahCStringPool.publishTransient(_:)` 64 槽环形缓冲区托管）。**绝不要返回 `withCString { ... }` 闭包内部的局部悬垂指针，也不要依赖 `(str as NSString).utf8String` 的 autorelease 生命周期**！
> 2. 凡是在 `purahUpdateContext` 中读取 `viewPtr` 时，**必须**使用 `Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()`（绝不要 `takeRetainedValue()`，否则会导致 ARC 双重释放崩溃）。

### 5.2 数据驱动轨条与分档芯片 Wire 模型 (`PurahExternalPluginSDK.swift`)

#### 1. 复合轨条状态 (`PurahExternalRailBarState` -> `purahRailBarStateJSON`)
```swift
// 单段进度量表
PurahExternalRailBarState(
    style: "gauge",                    // "solid" | "gauge" | "segmented"
    colorHex: "#FF6B6B",               // 可选覆盖色
    hasContent: true,                  // false 时透明度降为 0.40
    isGradient: false,
    ratio: 0.65,                       // 0.0 ... 1.0
    isAlerting: false,
    segments: nil,                     // 多段并排可传 [PurahExternalGaugeSegment(id: "cpu", ratio: 0.7, colorHex: "#00E5A3")]
    minimumVisibleFill: 4.0,
    accessibilityValueLabel: "65%"
).toCString()
```

#### 2. 分档子项列表 (`[PurahExternalSubItem]` -> `purahSteppedItemsJSON`)
```swift
PurahExternalSubItem(
    id: "com.example.focus-deep",      // 唯一子项 ID（不可为空）
    title: "Deep Work",                // 主标题（不可为空）
    subtitle: "50 min session",        // 可选副标题
    systemIcon: "timer",               // SF Symbols 名称
    badge: "50m",                      // 可选右上角等宽胶囊徽标
    state: "normal",                   // "normal" | "ongoing" | "alerting" | "inactive" | "running"
    gaugeRatio: 0.8,                   // 0.0 ... 1.0
    gaugeStyle: "solid",               // "solid" | "segmented" | "wave" | "none"
    gaugeValue: nil,
    showsRowFill: false,
    tintColorHex: "#FF6B6B",
    isPinned: false
)
```
> **分档卡片重要契约**：
> - 宿主已绘制：8pt 芯片条、卡片背景、26pt 图标块、`title`、`badge`、`subtitle`、以及齿轮/图钉按钮 (`⚙️ 📌`)。
> - `purahCreateSteppedRowAccessoryWithContext` 只放一个紧凑内联操作按钮（高度 `<= 22pt`）。
> - `purahCreateSteppedDrawerContentWithContext` **仅在芯片被拉高至剩余主体高度 `>= 48pt` 时才会显示**，**严禁在其中重复绘制图标、标题或徽标**。
> - `purahCreateOverviewDrawerContentWithContext` 仅在用户悬停或钉住 `+N more` 折叠胶囊时展示，**必须排除 `context.visibleSubItemIds`** 且**严禁自己画第二个标题栏**。

#### 3. 分档布局策略 (`PurahExternalDecomposedPolicy` -> `purahDecomposedPolicyJSON`)
```swift
PurahExternalDecomposedPolicy(
    maxRailItems: 3,                   // 在轨最大显示芯片数
    minChipHeight: 56.0,               // 芯片最低高度（可点击指标 >= 56pt，日程 >= 40pt，待办 >= 32pt）
    maxChipHeight: 185.0,
    spacing: 2.5,
    overflowStrategy: "smartFold"      // "smartFold"（推荐）| "truncate" | "compactScale"
).toCString()
```

### 5.3 宿主双向通信桥 (`PurahHostBridge.shared`) 与 AI 调用

`PurahExternalPluginSDK.swift` 已自动导出 `purahSetHostActionBridge`，插件直接调用 `PurahHostBridge.shared`：
- `expand(pluginId:)` / `dismiss(pluginId:)` / `togglePin(pluginId:)`
- `showToast(pluginId:message:)` / `showWarning(pluginId:message:)`
- `openSettings(pluginId:)` / `requestLayoutRecalculation(pluginId:)`
- `performHaptic(pluginId:type:)`（`"alignment"` 或 `"levelChange"`）
- `setDecomposed(pluginId:_:)`（切换并持久化复合/分档模式）
- `askAI(pluginId:requestId:prompt:system:privacy:)`（`privacy`: `"remote"` 或 `"localOnly"`）
- `sendHandoff(pluginId:payload:targetPluginId:targetId:)`（向另一已启用 Pod 发送跨模块联动载荷；JS 插件对应 `purah.sendHandoff(payload, targetPluginId, targetId)` 以及导出 `handoffTargets(ctx)` 与 `onReceiveHandoff(targetId, payload, ctx)`）

**借用宿主 AI 助理规则**：
1. 清单必须声明 `"usesAI": true`（否则宿主直接返回错误回复，不消费 API 额度）。
2. 插件导出 `@_cdecl("purahHandleAIResponse")` 接收 `(requestIdPtr, answerPtr, errorPtr)`。`answerPtr` 与 `errorPtr` 恰有一个非空；C 字符串仅在回调期间有效，必须立刻 `String(cString:)` 拷贝。
3. `privacy: "localOnly"` 仅当用户配置了本机端侧模型（Apple Intelligence）时才会放行；若配置的是远端或 CLI Agent，宿主**直接拒绝**而绝不静默外发。`<think>` 推理标签会在返回前自动剥离。
4. 严禁在 SwiftUI `body` 中调用 `askAI`，必须由明确的交互事件触发。

### 5.4 声明式顶栏与 3 层设置体系 (C-ABI 版)

#### 声明式顶栏 (`purahHeaderAccessoryJSON` & `purahHeaderTrailingItemsJSON` & `purahOnHeaderAction`)
```
[Icon] Title  [HeaderAccessory]          [HeaderTrailingItems...] | [⚙️] [📌]
```
- **左副徽标 / 菜单**：`PurahExternalHeaderAccessory.badge("3 ZEN", colorHex: "#FF6B6B")` 或 `.menu(text:systemIcon:options:)`。
- **右工具栏按钮 / 菜单**：`PurahExternalHeaderTrailingItem.button(id:systemIcon:help:colorHex:)` 或 `.menu(id:systemIcon:help:options:)`。
- 点击回调由 `@_cdecl("purahOnHeaderAction")` 接收 `(contextJSON, actionIdPtr)`。

#### 3 层设置体系
1. **Layer 1（宿主自动绘制）**：插件名片（图标/版本/描述/启用开关）、复合 vs 分档模式切换卡（当支持分档时）、强调色选择器（`PurahColorPickerField`）与重置按钮。**插件绝不要重复绘制开关、模式切换或颜色选择器！**
2. **Layer 2（声明式 Schema — 推荐零 UI 代码）**：导出 `purahSettingsSchemaJSON`（返回 `[PurahExternalSettingSection]`，支持 `.toggle`, `.segmented`, `.pills`, `.slider`, `.stepper`, `.button`, `.info`）和 `purahOnSettingChanged(contextJSON, key, value)`。
3. **Layer 3（SDK 自定义设置视图）**：若需要更丰富交互，导出 `purahCreateSettingsViewWithContext`，并使用 SDK 提供的 `PurahExternalSettingsCard`、`PurahExternalSettingToggleRow`、`PurahExternalSettingPillPickerRow`、`PurahExternalSettingSliderRow`、`PurahExternalSettingStepperRow`、`PurahExternalSettingActionRow`。

### 5.5 系统权限与签名说明
- **TCC 权限模型**：由于 macOS 将所有 TCC 授权归属于宿主 App (`com.rheatin.purah`)，外部 `.dylib` 不能自行弹窗申请权限。插件在清单 `"permissions"` 中声明所需能力后，用户可在 **系统 → 权限** 面板授予；运行时通过 `context.grantedPermissions` 判断是否已获授权。
- **代码签名与 Hardened Runtime**：Purah 宿主在 `Purah.entitlements` 中已配置 `com.apple.security.cs.disable-library-validation` 以支持本地 `Dev: Load Package...` 加载未绑定 Team ID 的插件动态库；但加载器仍通过 `SecStaticCodeCheckValidity` 校验二进制完整性（`swift build -c release` 在 Apple Silicon macOS 上会自动生成合法 ad-hoc 签名，切勿剥离签名）。

### 5.6 沙箱插件的运行时上限

以下上限由宿主在边界强制执行，插件无需配置，内置 Pod 不受影响。

| 限制项 | 数值 | 超限行为 |
| :--- | :--- | :--- |
| JavaScript 单次入口执行时长 | 2 秒 | 死循环被终止（`JavaScript execution terminated.`），抽屉进入错误态 |
| 声明式节点载荷 | 512 KiB，嵌套深度 32 | 超限 JSON 在 `JSONDecoder` 递归前被拒绝 |
| 单个存储值 | 256 KiB | 丢弃写入并记录运行时错误 |
| 每插件存储键数 | 256 | 超出后拒绝新键 |
| 日志输出 | 每分钟 200 条 | 其余消息被抑制，每个窗口只提示一次 |
| 轮询间隔 | 最低 1 秒 | 低于 1 的 `pollingInterval` 被钳制，不会拒绝加载 |

执行时限通过运行时解析的 `JSContextGroupSetExecutionTimeLimit` 安装；系统若
不提供该符号，宿主记录警告并继续加载插件。

`purah.log` 与 `console.*` 每个插件共用一个令牌桶。请把它们用于诊断，
不要在每帧渲染里持续输出；变化的状态应放进渲染节点。

---

## 6. Track 2：完整可编译外部插件实战范例 (`Examples/PurahExamplePlugin`)

以下代码与仓库内置 `Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift` 保持同步，完整展示了 **ABI v1 参数化触觉原语 (`PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton`) + `purahUpdateContext` 实时主题响应 + `PurahCStringPool` 线程安全导出 + 声明式轨条/顶栏 + 分档芯片与渐进披露主体 + 总览去重**：

```swift
// Sources/<YourPluginTarget>/PurahExamplePlugin.swift
import SwiftUI
import AppKit
import Observation

// MARK: - 1. 实时上下文会话容器 (purahUpdateContext -> @Observable)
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

// MARK: - 2. 数据模型与命名空间隔离持久化状态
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

// MARK: - 3. 复合抽屉纯内容视图（零主题分支，自动适配全部内置与市场/自定义主题）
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

// MARK: - 4. C-ABI 导出符号（完整契约见 Examples/PurahExamplePlugin）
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
> 完整实现（含 `purahCreateSettingsViewWithContext`、`purahHeaderAccessoryJSON`、`purahHeaderTrailingItemsJSON`、`purahOnHeaderAction`、`purahSteppedItemsJSON`、`purahDecomposedPolicyJSON`、`purahCreateSteppedRowAccessoryWithContext`、`purahCreateSteppedDrawerContentWithContext`、`purahCreateOverviewDrawerContentWithContext`、`purahDynamicBarColorHex`、`purahDynamicAccentColorHex`、`purahOnPollingTick`、`purahOnRailBarTapWithContext`）见仓库 `Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift`。

---

## 7. 本地开发与热重载工作流

### Track 1（JavaScript 轻量插件，零重启）

1. 新建插件目录，放入 `manifest.json` 与 `main.js`（或 `index.js` / `manifest.entry` 指定的相对路径），目录内不要包含 `Package.swift`。
2. 打开 Purah 设置（`Cmd + ,`），进入 **Market (Plugins)**，点击 **Dev: Load Package...** 并选择该目录。
3. 在审核弹窗中确认安装，插件会立即挂载至边缘轨条，无需重启 Purah。
4. 编辑磁盘上的 `main.js` 或 `manifest.json` 后，点击已安装卡片上的 **Reload**（或再次通过 **Dev: Load Package...** 选中同一目录）。`JSPluginLoader.reloadPlugin` 会销毁旧的 `JSContext` 并在同一进程内热重载新代码，全程零重启。

### Track 2（原生 Swift C-ABI 插件）

1. 新建独立目录与 `Package.swift`（`.library(..., type: .dynamic, ...)`），原样拷贝 `PurahExternalPluginSDK.swift` 并编写插件源码。
2. 打开 Purah 设置（`Cmd + ,`），进入 **Market (Plugins)**，点击 **Dev: Load Package...** 并选择包含 `Package.swift` 的目录或已编译的 `.dylib`。
3. Purah 在后台执行 `swift build -c release`、校验代码签名与 ABI 版本，并通过 `dlopen` 挂载至边缘轨条。
4. 修改源码后点击卡片上的 **Rebuild / Update**。若同一路径的 `.dylib` 已在本进程内 `dlopen` 驻留，macOS 会保留已映射镜像；此时按提示点击一键 **Restart & Load** 即可载入新编译的二进制镜像。

> **只认代码，不认空清单**：**Dev: Load Package...** 接受 JavaScript 插件目录（`manifest.json` + 入口脚本）、Swift Package 目录（`Package.swift`）或已编译的 `.dylib`。仅含 `manifest.json` 而无脚本或 Swift Package 的目录会被拒绝。

---

## 8. Track 3：宿主内置插件开发参考 (`PurahPodPlugin`，仅限 Purah 仓库内部)

> **仅适用于直接在 Purah 主仓库内贡献内置模块的开发者**。第三方独立插件请使用 Track 1（第 3 节）或 Track 2（第 4 至 6 节）。

### 8.1 核心协议 (`PurahPodPlugin`)
```swift
@MainActor
public enum PurahRailBarDescriptor {
    case solid(color: Color? = nil, hasContent: Bool = true, isGradient: Bool = false)
    case gauge(
        segments: [PurahGaugeSegment],
        trackColor: Color? = nil,
        minimumVisibleFill: CGFloat = 4,
        accessibilityValueLabel: String? = nil
    )
    case audioWave(
        style: MusicRailStyle,
        subStyle: DynamicWaveformSubStyle,
        track: MusicTrackInfo,
        progress: Double,
        samples: [Double],
        isPlaying: Bool,
        isAnimated: Bool,
        rhythmOffsetMs: Double = 0
    )
}
```
内置插件实现 `PurahPodPlugin`（详见 `Sources/PurahUI/Plugins/PurahPodPlugin.swift`）并向 `PluginRegistry.shared` 注册，通过 `PurahPluginContext` 访问：
- **状态与几何**：`edge`、`railWidth`、`slotHeight`、`drawerWidth`、`isExpanded`、`isPinned`、`accentColor`、`palette`、`visibleSubItemIds`。
- **存储沙盒**：`context.storage`（`ScopedPluginStorage`）与 `context.fileStorage`（`PurahPluginFileStorage` + `PurahDiskRepository<Item>`，**`isFavorite == true` 条目享有 Star 永久免死保护**，不会被过期清理或配额修剪）。
- **受控动作**：`requestExpand(_:)`、`requestDismiss(_:)`、`togglePin(_:)`、`acknowledgeAlert(id:)`、`requestLayoutRecalculation()`、`openSettings()`、`showToast(_:_:)`、`showWarning(_:)`、`performHaptic(_:)`、`playSound(_:)`、`requestCapability(_:)`。
- **Kit 与 UI**：`PurahAdaptiveTierDrawer`（8pt 迟滞分档）、`PurahScrollableBody`、`PurahOverviewList(showsHeader: false)`、`PurahDeclarativeSettingsView` / `PurahSettingsControls`、`PurahAIService.ask(_:system:privacy:)`。

---

## 9. AI Agent 交付前自检清单与验证命令

### 9.1 Track 1（JavaScript 插件）交付核查清单与离线校验命令

交付前可在插件根目录执行快速离线语法校验：

```bash
python3 -m json.tool manifest.json >/dev/null && echo "PASS: manifest.json valid JSON"
node --check main.js && echo "PASS: main.js valid JS syntax"
```

并逐项核对：
1. **[ ] 目录布局合法**：包含 `manifest.json` 与入口脚本（`main.js`、`index.js` 或相对路径 `manifest.entry`），不含 `Package.swift`，未使用 `require()`，且无指向目录外的符号链接。
2. **[ ] 清单字段合法且无碰撞**：`id` 满足 `^[A-Za-z0-9._-]{1,64}$` 且不与内置 ID 冲突；`minimumDrawerHeight >= 120.0` 且 `preferredDrawerHeight >= minimumDrawerHeight + 24.0`；`displayName <= 14` 字符不致顶栏被截断为 `...`。
3. **[ ] 声明式节点与非节点钩子契约严格匹配**：`renderDrawer`、`renderSteppedRowAccessory`、`renderSteppedBody` 与 `renderOverview` 仅使用 12 种 `PurahDeclarativeNode`；若导出 `settingsSchema`，所有项使用 `id`、`boolValue`/`stringValue`/`doubleValue`、`minValue`/`maxValue`/`badgeText`、`options: [{ id, title }]`；若导出 `menuOptions`，使用 `isDisabled` 而非 `isDestructive`。
4. **[ ] 高度预算与滚动体验**：核心交互按钮在默认抽屉高度下首屏可见；复合态、分档主体与 `+N more` 总览在高度受限时均可顺滑纵向滚动，无不可达内容。
5. **[ ] 主题优先零硬编码**：主视觉控件与 `steppedItems` 不硬编码 `colorHex` / `tintColorHex`（优先省略或使用语义 `tone`），切换 **Liquid Native / Sheikah Slate / Daylight Paper / Tactile Studio** 时表面材质与强调色即时同步更新。
6. **[ ] 持久化与刷新闭环**：交互状态与 `onSettingChanged` 变更均通过 `purah.storage.set` 写入隔离存储，并在 `settingsSchema(ctx)` 与视图钩子中回显最新状态。
7. **[ ] 无异常加载与热重载验证**：通过 `JSPluginLoader` 或 **Dev: Load Package...** 加载后 `runtimeState == .ready`，修改 `main.js` 点击 **Reload** 可零重启生效。

### 9.2 Track 2（原生 Swift C-ABI）必跑终端自检命令

独立 Coding Agent 在汇报 Track 2 原生外部插件开发完成前，必须在插件仓库根目录依次执行以下验证命令并逐项核对 14 条清单：

```bash
# 1. Release 零警告/零错误编译（若在沙盒外环境可省略 --disable-sandbox）
swift build -c release --disable-sandbox

# 2. 验证 C-ABI 符号导出完整性（确认以下关键符号均以 T 类型存在于动态库导出表）
nm -gU .build/release/lib*.dylib | grep _purah

# 3. 反模式静态扫描（必须输出 0 条命中）
grep -rnE "\.(ultraThinMaterial|regularMaterial|thinMaterial|thickMaterial|glassEffect)" Sources/ && echo "❌ FAIL: Found forbidden system material" || echo "✅ PASS: Material hygiene clean"
grep -rnE "PurahExternalElevatedCard|PurahExternalRecessedField|PurahExternalTactileButton" Sources/ | head -n 5

# 4. 代码签名完整性校验（ad-hoc 或 Developer ID 均可通过）
codesign -dv --verbose=2 .build/release/lib*.dylib
```

### 9.3 Track 2（原生 Swift C-ABI）14 项交付核查清单

1. **[ ] SDK 原样拷贝**：`PurahExternalPluginSDK.swift` 从 `Purah.app` 或官方仓库**逐字原样拷贝**至 `Sources/<Target>/PurahExternalPluginSDK.swift`，未删改任何类型与符号。
2. **[ ] Package 类型正确**：`Package.swift` 声明 `.library(name: "<Target>", type: .dynamic, targets: ["<Target>"])`、`platforms: [.macOS(.v14)]` 且 `dependencies: []`（零外部包依赖）。
3. **[ ] 零编译错误与零警告**：`swift build -c release` 退出码为 `0` 且无任何 Swift 6 并发或弃用警告。
4. **[ ] 必需 C-ABI 符号全部导出**：`nm -gU` 确认至少包含 `_purahPluginManifestJSON`、`_purahPluginABIVersion`（返回 `"1"`）、`_purahCreateDrawerViewWithContext`、`_purahUpdateContext`、`_purahSetHostActionBridge`。
5. **[ ] 清单字段合法且无碰撞**：`id` 满足 `1~64` 字符 `[A-Za-z0-9._-]` 且不与内置 ID 冲突；`defaultEdge`、`preferredZone`、`category`、`permissions`、`alertStyle` 拼写与大小写完全符合第 2 节规范表。
6. **[ ] 高度区间合法 (`minimumDrawerHeight >= 120` & `preferred > minimum`)**：复合抽屉明确满足 `minimumDrawerHeight >= 120.0` 且 `preferredDrawerHeight >= minimumDrawerHeight + 24.0`，绝不设成相等。
7. **[ ] 最小高度零裁剪与双态可滚动**：在 `minimumDrawerHeight` 下核心控件不被裁切；复合抽屉、`+N more` 总览与分档主体在内容超出当前 `slotHeight` 时必须可顺滑纵向滚动（无双层嵌套 `ScrollView` 死锁），且顶栏标题不因过长徽标或过多按钮被截断。
8. **[ ] 宿主外壳边界干净**：复合抽屉中**未**手绘 8pt 轨条、未手绘毛玻璃外框、未手绘自定义标题栏或图钉/齿轮按钮；顶栏扩展通过 `purahHeaderAccessoryJSON` 与 `purahHeaderTrailingItemsJSON` 声明。
9. **[ ] 零系统材质反模式**：源码中**零** `.ultraThinMaterial`、`.regularMaterial`、`.thinMaterial`、`.thickMaterial`、`.glassEffect`；所有内卡、输入井、按钮均使用 `PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton`。
10. **[ ] 主题零硬编码与 `purahUpdateContext` 实时响应**：使用 `@Observable` `PluginViewSession` + `NSMapTable.weakToStrongObjects()` 在 `purahUpdateContext` 更新 `session.context`，**无** `if themeId == ...` 主题分支，切换任意内置或市场主题时同帧实时重绘。
11. **[ ] 分档与总览边界规范（如支持分档）**：未在 `defaultDecomposed` 违背默认合并原则；`purahCreateSteppedDrawerContentWithContext` 不重复画图标/标题/徽标；`purahCreateOverviewDrawerContentWithContext` 已过滤 `context.visibleSubItemIds` 且不绘制第二个标题栏。
12. **[ ] 权限与 AI 声明一致**：若读取 `context.grantedPermissions` 对应的系统能力，已在清单 `permissions` 中声明；若调用 `PurahHostBridge.shared.askAI`，已在清单声明 `"usesAI": true` 并导出 `purahHandleAIResponse`。
13. **[ ] 指针与 ARC 内存安全**：所有返回静态 C 字符串的函数均使用 `PurahCStringPool.internStatic(...)`，动态载荷使用 `.toCString()` / `.encodeListToCString(...)`（`PurahCStringPool.publishTransient`）；`purahUpdateContext` 严格使用 `takeUnretainedValue()`。
14. **[ ] 存储隔离与无私有定时器**：`UserDefaults` 键名全部以 `purah.plugin.<pluginId>.` 开头（大文件写入 `context.storageDirectoryPath`）；轮询全部由清单 `pollingInterval` + `purahOnPollingTick` 驱动，未私自创建周期性 `Timer`。
