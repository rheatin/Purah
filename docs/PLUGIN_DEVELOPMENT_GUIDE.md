# Project Purah - 插件开发权威指南 (Plugin Development Guide)

欢迎为 **Project Purah (macOS Magnetic Edge Rails & Ambient Ergonomic Kernel)** 开发插件！
Purah 采用模块化、解耦且强类型安全的插件架构，允许开发者（以及独立运行的 AI Coding Agent）在不修改核心布局引擎、甚至完全无需访问 Purah 宿主源码仓库的前提下，构建具备原生物理质感、全面自动适配内置主题与市场/自定义主题、高帧率动效与严密沙盒隔离的边轨小组件与抽屉卡片。

---

## 0. 给 AI Agent 的零上下文独立开发契约 (Zero-Context AI Agent Quick-Bootstrap Contract)

如果你是一个运行在**完全独立仓库**中的 Coding Agent，手里**没有任何 Purah 宿主源码**，仅靠本指南与单文件 `PurahExternalPluginSDK.swift`，请严格按以下步骤在一次尝试内交付 100% 合格的 Purah 插件：

### Step 1 — 原封不动定位并拷贝 `PurahExternalPluginSDK.swift`（无需宿主仓库）
按以下优先级查找官方 SDK 单文件：
1. **标准安装路径（首选）**：
   `/Applications/Purah.app/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift`
2. **任意安装路径回退（Spotlight Bundle ID 查找）**：
   ```bash
   APP_PATH=$(mdfind "kMDItemCFBundleIdentifier == 'com.rheatin.purah'" | head -n 1)
   cp -p "$APP_PATH/Contents/Resources/PluginSDK/PurahExternalPluginSDK.swift" Sources/<YourPluginTarget>/
   # 亦同步内置于 Bundle 资源内：
   # "$APP_PATH/Contents/Resources/Purah_PurahUI.bundle/Contents/Resources/Resources/PurahExternalPluginSDK.swift"
   ```
3. **如果你当前就在 Purah 主仓库内**：
   `Sources/PurahUI/Resources/PurahExternalPluginSDK.swift`

> **铁律**：将 `PurahExternalPluginSDK.swift` **逐字原样**拷入你的 Target 目录 `Sources/<YourPluginTarget>/PurahExternalPluginSDK.swift`。**绝对不要手写简化、删改或重新声明 SDK 内的任何结构体、桥接符号或触觉原语**。

### Step 2 — 规范的独立 `Package.swift`
外部插件是零外部依赖的 Swift 6 `.dynamic` 动态库，仅链接 Apple 原生系统框架（`SwiftUI`、`AppKit`、`Foundation`、`Observation`）：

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
            dependencies: [] // 严禁引入 PurahCore / PurahUI 等宿主包依赖
        )
    ]
)
```

### Step 3 — 架构路径决策（默认必选 C-ABI 桥接）
- **独立外部仓库 / 第三方开发者 / 自主 Agent（默认）**：**必须使用 Zero-Dependency C-ABI Bridge（`@_cdecl` + `PurahExternalPluginSDK.swift`）**。宿主通过 `Dev: Load Package...` 编译该 Swift Package 并用 `dlopen` 挂载你的 `.dylib`。
- **宿主内置路径（`PurahPodPlugin` Swift 协议）**：**仅限**直接向 Purah 主仓库 `Sources/PurahUI/Plugins/BuiltIn/` 提交代码的内部贡献者。独立仓库永远不要尝试 `import PurahCore` 或 `import PurahUI`。

---

## 1. 架构总览与核心设计原则

Purah 由三大解耦模块构成：
- **`PurahCore`**：基础数据模型、人机工程学自动排版 (`PurahWorkspaceStore.resolvedPhysicalLayout` + `SpringConstraintSolver`)、系统服务与独立存储 (`ScopedPluginStorage`)。
- **`PurahUI`**：SwiftUI 视图体系、插件协议 (`PurahPodPlugin`)、运行时上下文 (`PurahPluginContext`)、主题引擎 (`PurahThemePack` / `PurahSurfaceTokens`) 与动态加载器 (`PluginDynamicLoader`)。
- **`PurahApp`**：AppKit 窗口生命周期 (`AmbientRailWindow`)、高灵敏边缘监视器 (`EdgeMouseMonitor`) 与多屏协调器。

### 核心设计守则 (Golden Rules)：
1. **Swift 6 并发安全**：所有 UI 与状态类型均标注 `@MainActor`，跨任务边界遵循 `Sendable`。
2. **宿主独占边轨与卡片外壳法则 (Host-Owned Rail & Chrome Rule - 铁律)**：
   - **严禁插件自绘 8pt 边缘轨条**：屏幕边缘的 8pt 物理轨条（无论复合模式还是分档芯片模式）100% 由宿主 (`PurahUI`) 绘制，严禁在轨条上渲染任何自定义 `NSView`、文字或图标！插件仅通过数据模型描述轨条状态（内置插件返回 `PurahRailBarDescriptor`，外部 C-ABI 插件返回 `purahRailBarStateJSON` 与 `purahSteppedItemsJSON`）。
   - **严禁插件自绘卡片背景、顶栏或图钉/齿轮按钮**：无论是复合抽屉卡片、分档单行芯片卡，还是 `+N more` 合并总览卡，其外层背景（`.liquidDrawerBackground`）、贴轨形状、标题栏、图标块以及右侧的齿轮/图钉按钮（`PurahDrawerHeaderTools`）均 100% 由宿主绘制。插件只提供**纯主体内容视图**，并通过声明式 JSON（`purahHeaderAccessoryJSON` / `purahHeaderTrailingItemsJSON`）注入顶栏徽标或工具按钮。
   - **严禁绕过触觉主题引擎**：插件内部禁止使用 `.ultraThinMaterial`、`.regularMaterial`、`.thinMaterial`、`.thickMaterial`、`.glassEffect` 或私自堆叠阴影。一切内部卡片、输入槽、按键必须使用 SDK 原语 `PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton`。
3. **宿主几何边界与最小高度不裁剪法则 (Host Clamping & Non-Clipping Invariant)**：
   - 复合抽屉在清单中声明的 `minimumDrawerHeight` 会被宿主强制钳制在 **`>= 120.0` pt** 的人机工学下限；`preferredDrawerHeight` 必须严格大于 `minimumDrawerHeight`（宿主会强制至少 `+24.0` pt 展开区间，**绝不要把两者设成相等**）。
   - 宿主通过 `PurahClampedPluginContainerView`（开启 `clipsToBounds = true` 与自适应零边框翻转 `NSScrollView`）将外部插件的 `NSHostingView` 严格限制在 `slotHeight` 扣除顶栏和内边距后的安全区域内：你的视图在 `minimumDrawerHeight` 下**绝对不能**出现按钮被截断、文字重叠或被迫顶翻顶栏的问题。普通变长列表和 `+N more` 总览内容推荐直接返回纯 `VStack`（由宿主统一提供滚动与裁剪）；若布局需要固定顶/底操作栏并做局部滚动，也可以安全使用 `ScrollView(.vertical)`（宿主会自动检测内层垂直 `NSScrollView` 并交出精确视口高度，避免双层滚动冲突），切勿写死超过 `minimumDrawerHeight` 的固定高度。
4. **物理共面等高法则 (Co-Planar Rule)**：单卡片抽屉在滑出时，高度必须与母体轨条像素级等高 (`drawerHeight == barHeight`)，杜绝视觉脱节。
5. **默认合并法则 (Default Composite Principle)**：拆解始终是显式可选的。所有插件在全新安装时默认应处于复合抽屉模式（省略 `defaultDecomposed` 或设为 `false`），仅当插件天生以多条并行芯片为核心体验时才在清单显式声明 `"defaultDecomposed": true`。用户在 Live Rail Sculptor (`⌃⌥E`) 或设置中的切换由宿主持久化，永远优先于清单默认值。
6. **命名空间隔离持久化法则**：独立插件若使用 `UserDefaults.standard`，所有键名**必须**带插件唯一前缀（`purah.plugin.<pluginId>.<key>`）；大文件、缓存与附件必须写入 `context.storageDirectoryPath`（即 `~/Library/Application Support/Purah/Plugins/<pluginId>/`），严禁将大二进制数据塞入 `UserDefaults`。

### 双轨开发模式对照表 (Two Development Tracks)

| 维度 | 模式 A：独立外部插件开发（第三方 / AI Agent 默认首选） | 模式 B：宿主内置插件开发（仅限 Purah 仓库核心贡献者） |
| :--- | :--- | :--- |
| **适用人群** | 第三方开发者、社区创作者、独立仓库 AI Agent | Purah 核心维护者、官方深度内置功能研发 |
| **工程依赖** | **完全零宿主依赖**，无需克隆 Purah 主仓库，仅依赖 `SwiftUI`、`AppKit`、`Observation` | 强依赖 `PurahCore` 与 `PurahUI` 模块 |
| **开发方式** | 新建独立 Swift Package（`.dynamic` library），拷入单文件 `PurahExternalPluginSDK.swift` | 在 Purah 源码树 `Sources/PurahUI/Plugins/BuiltIn/` 下新增 Swift 文件 |
| **接入契约** | `@_cdecl` C-ABI 导出符号 + `PurahExternalContext` + `PurahHostBridge.shared` | 实现 `PurahPodPlugin` 与 `PurahPodCapabilityProvider` 协议 |
| **主题与触觉适配** | 直接使用 `PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton` 及 `context.theme` + `purahUpdateContext` 实时刷新 | 直接使用内部组件 `PurahSurfaceTokens`、`PurahRecessedWell`、`PurahAdaptiveTierDrawer`、`PurahSettingsControls` 等 |
| **调试与热载** | 打开 Purah 设置面板点击 **`Dev: Load Package...`**，自动编译、签名验证与挂载 | 重新构建运行整个 Purah 宿主应用（`./build.sh` 或 Xcode） |
| **分发形式** | 编译为 `.dylib` 动态库或分发独立 Swift Package 源码仓库 | 合并入主分支并跟随宿主版本打包分发 |

---

## 2. 插件元数据清单 (`PurahPluginManifest`)

每个插件必须提供静态清单（外部 C-ABI 插件通过 `@_cdecl("purahPluginManifestJSON")` 返回 JSON 字符串，内置插件提供 `nonisolated var manifest: PurahPluginManifest`）：

```swift
public struct PurahPluginManifest: Identifiable, Codable, Sendable, Equatable {
    public let id: String                        // 唯一 ID（1~64 字符，仅限 A-Z a-z 0-9 . _ -，不得以 . 开头、不得包含 .. 或 /，推荐反向域名如 "com.myorg.pomodoro"）
    public var displayName: String               // 界面显示名称
    public var systemIcon: String                // SF Symbols 图标名，如 "flame.fill"
    public var author: String                    // 作者或组织名
    public var version: String                   // 语义化版本号，如 "1.0.0"
    public var description: String               // 插件功能简述
    public var defaultEdge: MountEdge            // 默认吸附屏幕边缘："left" 或 "right"
    public var preferredZone: ZoneType           // 人体工学分区："glance"（上部速览）、"goldenAction"（中部黄金）、"quickFlick"（下部快弹）
    public var ergonomicWeight: Double           // 弹性排版权重，通常在 20.0 ~ 50.0 之间
    public var minLengthRatio: Double            // 沿屏幕全高最小预留比例，如 0.15
    public var defaultColorHex: String           // 品牌特征色十六进制，如 "#FF6B6B"
    public var defaultDrawerWidth: Double        // 抽屉展开宽度（标准卡片推荐 260~320pt，终端等超宽工具可设 520pt）
    public var category: PluginFootprintCategory // "Lightweight" | "System Service" | "Heavy / Metal GPU"
    public var permissions: [PluginPermission]   // 所需系统权限数组（见下表）
    public var website: String?                  // 可选主页 URL
    public var tags: [String]                    // 搜索与分类标签数组
    public var isCommunity: Bool                 // 第三方/社区插件设为 true
    public var downloadUrl: String?              // 可选下载地址
    public var minimumDrawerHeight: Double?      // 复合抽屉最小高度（宿主强制下限 >= 120.0pt）
    public var preferredDrawerHeight: Double?    // 复合抽屉悬停展开首选高度（必须 > minimumDrawerHeight，宿主保底 +24.0pt）
    public var defaultDecomposed: Bool?          // 是否默认以分档芯片模式启动（需同时导出 purahSteppedItemsJSON）
    public var pollingInterval: Double?          // 宿主代管定时轮询间隔（秒，需同时导出 purahOnPollingTick）
    public var usesAI: Bool                      // 是否允许调用宿主 AI 助理（默认 false）
    public var supportsAlerts: Bool              // 是否会触发 Pod 边缘提醒（默认 false）
    public var alertStyle: PluginAlertStyle?     // 默认边缘提醒风格："breathingBeacon" | "sonarWave" | "subtleGlow"
}
```

### 清单 JSON 字段与枚举速查表（供 `purahPluginManifestJSON` 使用）

| JSON 字段 | 类型 | 合法字符串值 / 约束 |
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
| `minimumDrawerHeight` | `Double?` (可选) | 必须 `>= 120.0`（低于 120 会被宿主钳制到 120.0） |
| `preferredDrawerHeight` | `Double?` (可选) | 必须严格大于 `minimumDrawerHeight`（建议 `>= minimumDrawerHeight + 60`，宿主保底 `+24.0`） |
| `defaultDecomposed` | `Bool?` (可选) | `true` \| `false`（缺省等价 `false`，即遵循默认合并法则） |
| `pollingInterval` | `Double?` (可选) | 宿主代管轮询周期（秒），需导出 `purahOnPollingTick` |
| `usesAI` | `Bool` (可选，默认 `false`) | 调用 `PurahHostBridge.shared.askAI` 前必须设为 `true` |
| `supportsAlerts` | `Bool` (可选，默认 `false`) | 声明后才会出现在设置的单 Pod 提醒通道列表中 |
| `alertStyle` | `String?` (可选) | `"breathingBeacon"` \| `"sonarWave"` \| `"subtleGlow"` |

---

## 3. 外部插件 ABI v3 触觉表面与多主题自动适配指南（核心必读）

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

### 3.1 SDK 三大触觉表面原语

1. **凸起信息卡 (`+Z`) — `PurahExternalElevatedCard`**
   ```swift
   PurahExternalElevatedCard(context: session.context, cornerRadius: nil) {
       // 卡片内部内容（自动带 10pt 内边距）
   }
   ```
   - 完全由 ABI v3 参数化 `theme?.resolvedSurfaceSpec` 驱动：自动渲染顶光高光坡度 (`topLightSheenStrength` / `sheenSpecularCrispness`)、多层外阴影栈 (`PurahExternalSeatedShadowStackBackground`)、多层内阴影栈 (`PurahExternalInnerShadowStackOverlay`) 与多通道描边栈 (`PurahExternalStrokeStackOverlay`)，无需任何针对具体主题 ID 的硬编码分支。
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

### 3.2 `PurahExternalThemeTokens` 与 `PurahExternalContext` 精确签名

以下定义**逐字对应** `PurahExternalPluginSDK.swift`（ABI v3 向下兼容 v1/v2）：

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
    // Additive ABI v3 orthogonal parametric surface spec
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
    /// ABI v3 完整主题、物理材质与正交表面规范令牌
    public let theme: PurahExternalThemeTokens?

    public static func decode(from cString: UnsafePointer<CChar>) -> PurahExternalContext?
}
```

### 3.3 核心实时响应模式：`purahUpdateContext` + `@Observable` 会话容器（必学！）

宿主在以下时刻不会销毁重建你的 `NSHostingView`，而是通过 `@_cdecl("purahUpdateContext")` 将最新 `PurahExternalContext` 推入已有视图：
- 用户在设置里**实时切换主题**（内置或市场/自定义主题）或切换**浅色/深色外观**；
- 用户拖动**触觉物理滑杆（Tactility Sliders）**或修改插件强调色；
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

## 4. 完整 C-ABI 符号规范与 JSON 契约（模式 A：独立外部插件）

### 4.1 C-ABI 导出符号全表（`PluginDynamicLoader` 通过 `dlsym` 发现）

| C-ABI 导出符号名 | 函数签名 | 必须 / 可选 | 作用与调度时机 |
| :--- | :--- | :--- | :--- |
| `purahPluginManifestJSON` | `() -> UnsafePointer<CChar>` | **必须** | 导出插件静态 JSON 清单元数据 |
| `purahPluginABIVersion` | `() -> UnsafePointer<CChar>` | **推荐** | 返回当前 C-ABI 主版本号 `"1"` |
| `purahSetHostActionBridge` | `(PurahABIHostActionCallback) -> Void` | **推荐** | 宿主注入动作回调派发器（已内置于 `PurahExternalPluginSDK.swift`，无需重复定义） |
| `purahCreateDrawerViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | **必须** | 接收上下文 JSON，返回复合抽屉纯主体视图的 retained `NSHostingView` 指针 |
| `purahCreateDrawerView` | `() -> UnsafeMutableRawPointer` | 可选 | 无上下文回退工厂 |
| `purahUpdateContext` | `(UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void` | **强烈推荐** | 向已创建的视图推送最新 `PurahExternalContext`（实现主题、钉住、尺寸实时响应） |
| `purahRailBarStateJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 推荐 | 返回 `PurahExternalRailBarState` JSON（复合模式 8pt 边缘轨条状态：`"solid"` / `"gauge"` / `"segmented"`） |
| `purahHeaderAccessoryJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `PurahExternalHeaderAccessory` JSON（位于顶栏标题旁的徽标或下拉菜单） |
| `purahHeaderTrailingItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `[PurahExternalHeaderTrailingItem]` JSON（位于齿轮/图钉左侧的标准 20×20pt 工具按钮或菜单） |
| `purahOnHeaderAction` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | 可选 | `(contextJSON, actionIdPtr)` — 响应顶栏下拉菜单项或工具按钮点击 |
| `purahSettingsSchemaJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | **推荐** | 返回 `[PurahExternalSettingSection]` JSON，宿主原生合成 Layer 2 设置卡片 |
| `purahOnSettingChanged` | `(UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void` | **推荐** | `(contextJSON, key, value)` — 声明式设置项变更回调 |
| `purahCreateSettingsViewWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer` | 可选 | 自定义 Layer 3 设置视图工厂（使用 `PurahExternalSettingsCard` 等 SDK 组件） |
| `purahCreateSettingsView` | `() -> UnsafeMutableRawPointer` | 可选 | 无上下文版自定义设置视图工厂 |
| `purahSteppedItemsJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `[PurahExternalSubItem]` JSON；导出即启用分档 (Stepped Chips) 模式 |
| `purahDecomposedPolicyJSON` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `PurahExternalDecomposedPolicy` JSON（加载时读取一次） |
| `purahCreateSteppedRowAccessoryWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | 可选 | `(contextJSON, subItemId)` → 分档单行卡片右侧内联操作视图（齿轮/图钉左侧）；未知 id 返回 `nil` |
| `purahCreateSteppedDrawerContentWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | 可选 | `(contextJSON, subItemId)` → 仅在芯片拉高（`bodyHeight >= 48pt`）时渲染于单行下方的渐进主体；未知 id 返回 `nil` |
| `purahCreateOverviewDrawerContentWithContext` | `(UnsafePointer<CChar>) -> UnsafeMutableRawPointer?` | 可选 | `+N more` 合并总览抽屉的纯列表内容（严禁自绘第二个顶栏，必须过滤 `context.visibleSubItemIds`） |
| `purahOnRailBarTapWithContext` | `(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32` | 可选 | `(contextJSON, subItemId)` 点击回调；返回非零 (`1`) 抑制宿主默认展开与震动，返回 `0` 走默认逻辑 |
| `purahOnRailBarTap` | `() -> Void` | 可选 | 无上下文版轨条点击回调 |
| `purahOnMount` / `purahOnUnmount` | `() -> Void` | 可选 | Pod 挂载/卸载生命周期回调 |
| `purahDynamicBarColorHex` / `purahDynamicAccentColorHex` | `(UnsafePointer<CChar>) -> UnsafePointer<CChar>?` | 可选 | 返回 `"#RRGGBB"` 覆盖动态轨条色或强调色（空串或 `nil` 回退清单颜色） |
| `purahOnPollingTick` | `(UnsafePointer<CChar>) -> Void` | 可选 | 宿主代管定时回调（配合清单 `pollingInterval` 使用；禁止插件私自创建 `Timer`） |
| `purahHandleAIResponse` | `(UnsafePointer<CChar>, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void` | 可选 | `(requestId, answer, error)` — 接收 `PurahHostBridge.shared.askAI` 的异步回复 |

> ⚠️ **C 字符串与视图指针内存安全铁律**：
> 1. 凡是返回静态 C 字符串（如 ABI 版本、清单 JSON、固定色值）的函数，请使用 Swift 6 线程安全的 `PurahCStringPool.internStatic(_:)`；返回动态 JSON 的函数请使用 `.toCString()` / `.encodeListToCString(...)`（底层由 `PurahCStringPool.publishTransient(_:)` 64 槽环形缓冲区托管）。**绝不要返回 `withCString { ... }` 闭包内部的局部悬垂指针，也不要依赖 `(str as NSString).utf8String` 的 autorelease 生命周期**！
> 2. 凡是在 `purahUpdateContext` 中读取 `viewPtr` 时，**必须**使用 `Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()`（绝不要 `takeRetainedValue()`，否则会导致 ARC 双重释放崩溃）。

### 4.2 数据驱动轨条与分档芯片 Wire 模型 (`PurahExternalPluginSDK.swift`)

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

### 4.3 宿主双向通信桥 (`PurahHostBridge.shared`) 与 AI 调用

`PurahExternalPluginSDK.swift` 已自动导出 `purahSetHostActionBridge`，插件直接调用 `PurahHostBridge.shared`：
- `expand(pluginId:)` / `dismiss(pluginId:)` / `togglePin(pluginId:)`
- `showToast(pluginId:message:)` / `showWarning(pluginId:message:)`
- `openSettings(pluginId:)` / `requestLayoutRecalculation(pluginId:)`
- `performHaptic(pluginId:type:)`（`"alignment"` 或 `"levelChange"`）
- `setDecomposed(pluginId:_:)`（切换并持久化复合/分档模式）
- `askAI(pluginId:requestId:prompt:system:privacy:)`（`privacy`: `"remote"` 或 `"localOnly"`）

**借用宿主 AI 助理规则**：
1. 清单必须声明 `"usesAI": true`（否则宿主直接返回错误回复，不消费 API 额度）。
2. 插件导出 `@_cdecl("purahHandleAIResponse")` 接收 `(requestIdPtr, answerPtr, errorPtr)`。`answerPtr` 与 `errorPtr` 恰有一个非空；C 字符串仅在回调期间有效，必须立刻 `String(cString:)` 拷贝。
3. `privacy: "localOnly"` 仅当用户配置了本机端侧模型（Apple Intelligence）时才会放行；若配置的是远端或 CLI Agent，宿主**直接拒绝**而绝不静默外发。`<think>` 推理标签会在返回前自动剥离。
4. 严禁在 SwiftUI `body` 中调用 `askAI`，必须由明确的交互事件触发。

### 4.4 声明式顶栏与 3 层设置体系 (C-ABI 版)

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

### 4.5 系统权限与签名说明
- **TCC 权限模型**：由于 macOS 将所有 TCC 授权归属于宿主 App (`com.rheatin.purah`)，外部 `.dylib` 不能自行弹窗申请权限。插件在清单 `"permissions"` 中声明所需能力后，用户可在 **系统 → 权限** 面板授予；运行时通过 `context.grantedPermissions` 判断是否已获授权。
- **代码签名与 Hardened Runtime**：Purah 宿主在 `Purah.entitlements` 中已配置 `com.apple.security.cs.disable-library-validation` 以支持本地 `Dev: Load Package...` 加载未绑定 Team ID 的插件动态库；但加载器仍通过 `SecStaticCodeCheckValidity` 校验二进制完整性（`swift build -c release` 在 Apple Silicon macOS 上会自动生成合法 ad-hoc 签名，切勿剥离签名）。

---

## 5. 完整可编译外部插件实战范例 (`Examples/PurahExamplePlugin`)

以下代码与仓库内置 `Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift` 保持同步，完整展示了 **ABI v3 参数化触觉原语 (`PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton`) + `purahUpdateContext` 实时主题响应 + `PurahCStringPool` 线程安全导出 + 声明式轨条/顶栏 + 分档芯片与渐进披露主体 + 总览去重**：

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
> 完整实现（含 `purahCreateSettingsViewWithContext`、`purahHeaderAccessoryJSON`、`purahHeaderTrailingItemsJSON`、`purahOnHeaderAction`、`purahSteppedItemsJSON`、`purahDecomposedPolicyJSON`、`purahCreateSteppedRowAccessoryWithContext`、`purahCreateSteppedDrawerContentWithContext`、`purahCreateOverviewDrawerContentWithContext`、`purahDynamicBarColorHex`、`purahDynamicAccentColorHex`、`purahOnPollingTick`、`purahOnRailBarTapWithContext`）见仓库 `Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift`。

---

## 6. 本地开发与热重载工作流 (Local Development & Hot Reload)

1. 新建独立目录与 `Package.swift`（`.library(..., type: .dynamic, ...)`），拷贝 `PurahExternalPluginSDK.swift`（原样勿改）并编写你的插件源文件。
2. 打开 Purah 设置 (`Cmd + ,`) → **Market (Plugins)** → 点击右上角 **`Dev: Load Package...`**，选择包含 `Package.swift` 的目录或已编译的 `.dylib`。
3. Purah 自动在后台执行 `swift build -c release`、验证签名完整性与 ABI 版本、通过 `dlopen` 挂载至边缘轨条。
4. 修改源码后，点击右上角 **`Rebuild`** 重新编译。（注：若同一路径 `.dylib` 已在本进程内 `dlopen` 驻留，macOS 会返回缓存镜像，按提示重启 Purah 即可载入新编译的二进制镜像。）

> **只认代码，不认清单**：`Dev: Load Package...` 只接受含 `Package.swift` 的目录或 `.dylib` 文件，单独的 `manifest.json` 会被拒绝。

---

## 7. 模式 B：宿主内置插件开发参考 (`PurahPodPlugin` — 仅限 Purah 仓库内部)

> ⚠️ **仅适用于直接在 Purah 主仓库内贡献内置模块的开发者**；第三方独立插件请忽略本节，直接使用第 0~6 节的 C-ABI 方案。

### 7.1 核心协议 (`PurahPodPlugin`)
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

## 8. AI Agent 交付前自检清单与验证命令 (14-Item Pre-Delivery Verification Checklist)

任何独立 Coding Agent 在汇报外部插件开发完成前，**必须**在插件仓库根目录依次执行以下验证命令并逐项核对 14 条清单：

### 8.1 必跑终端自检命令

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

### 8.2 14 项交付核查清单 (全部打勾方可交付)

1. **[ ] SDK 原样拷贝**：`PurahExternalPluginSDK.swift` 从 `Purah.app` 或官方仓库**逐字原样拷贝**至 `Sources/<Target>/PurahExternalPluginSDK.swift`，未删改任何类型与符号。
2. **[ ] Package 类型正确**：`Package.swift` 声明 `.library(name: "<Target>", type: .dynamic, targets: ["<Target>"])`、`platforms: [.macOS(.v14)]` 且 `dependencies: []`（零外部包依赖）。
3. **[ ] 零编译错误与零警告**：`swift build -c release` 退出码为 `0` 且无任何 Swift 6 并发或弃用警告。
4. **[ ] 必需 C-ABI 符号全部导出**：`nm -gU` 确认至少包含 `_purahPluginManifestJSON`、`_purahPluginABIVersion`（返回 `"1"`）、`_purahCreateDrawerViewWithContext`、`_purahUpdateContext`、`_purahSetHostActionBridge`。
5. **[ ] 清单字段合法且无碰撞**：`id` 满足 `1~64` 字符 `[A-Za-z0-9._-]` 且不与内置 ID 冲突；`defaultEdge`、`preferredZone`、`category`、`permissions`、`alertStyle` 拼写与大小写完全符合第 2 节规范表。
6. **[ ] 高度区间合法 (`minimumDrawerHeight >= 120` & `preferred > minimum`)**：复合抽屉明确满足 `minimumDrawerHeight >= 120.0` 且 `preferredDrawerHeight >= minimumDrawerHeight + 24.0`，绝不设成相等。
7. **[ ] 最小高度下零裁剪**：在 `minimumDrawerHeight` 高度下不发生文字重叠、按钮被截断或内容溢出；普通变长列表与 `+N more` 总览直接返回 `VStack`（由宿主统一滚动），需要固定底栏/顶栏时再局部使用 `ScrollView(.vertical)`。
8. **[ ] 宿主外壳边界干净**：复合抽屉中**未**手绘 8pt 轨条、未手绘毛玻璃外框、未手绘自定义标题栏或图钉/齿轮按钮；顶栏扩展通过 `purahHeaderAccessoryJSON` 与 `purahHeaderTrailingItemsJSON` 声明。
9. **[ ] 零系统材质反模式**：源码中**零** `.ultraThinMaterial`、`.regularMaterial`、`.thinMaterial`、`.thickMaterial`、`.glassEffect`；所有内卡、输入井、按钮均使用 `PurahExternalElevatedCard`、`PurahExternalRecessedField`、`PurahExternalTactileButton`。
10. **[ ] 主题零硬编码与 `purahUpdateContext` 实时响应**：使用 `@Observable` `PluginViewSession` + `NSMapTable.weakToStrongObjects()` 在 `purahUpdateContext` 更新 `session.context`，**无** `if themeId == ...` 主题分支，切换任意内置或市场主题时同帧实时重绘。
11. **[ ] 分档与总览边界规范（如支持分档）**：未在 `defaultDecomposed` 违背默认合并原则；`purahCreateSteppedDrawerContentWithContext` 不重复画图标/标题/徽标；`purahCreateOverviewDrawerContentWithContext` 已过滤 `context.visibleSubItemIds` 且不绘制第二个标题栏。
12. **[ ] 权限与 AI 声明一致**：若读取 `context.grantedPermissions` 对应的系统能力，已在清单 `permissions` 中声明；若调用 `PurahHostBridge.shared.askAI`，已在清单声明 `"usesAI": true` 并导出 `purahHandleAIResponse`。
13. **[ ] 指针与 ARC 内存安全**：所有返回静态 C 字符串的函数均使用 `PurahCStringPool.internStatic(...)`，动态载荷使用 `.toCString()` / `.encodeListToCString(...)`（`PurahCStringPool.publishTransient`）；`purahUpdateContext` 严格使用 `takeUnretainedValue()`。
14. **[ ] 存储隔离与无私有定时器**：`UserDefaults` 键名全部以 `purah.plugin.<pluginId>.` 开头（大文件写入 `context.storageDirectoryPath`）；轮询全部由清单 `pollingInterval` + `purahOnPollingTick` 驱动，未私自创建周期性 `Timer`。
