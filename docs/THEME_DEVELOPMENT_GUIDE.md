# Project Purah — 主题开发权威指南 (Theme Development Guide)

欢迎为 **Project Purah (macOS Magnetic Edge Rails & Ambient Ergonomic Kernel)** 构建自定义主题！

Purah 采用 **微内核双轨可扩展主题架构（Microkernel Dual-Track Theme Architecture）**：宿主 UI 原语完全风格无关，不包含任何硬编码的主题样式分支。无论是零代码的纯声明式材质包，还是具备完整 SwiftUI `Canvas` / CoreGraphics / AppKit 绘制能力的程序化渲染包，开发者与独立运行的 AI Coding Agent 都可以在**完全不修改 Purah 宿主源码**的前提下，构建出任意视觉风格的主题。

---

## 0. 给 AI Agent 的零上下文独立开发契约 (Zero-Context AI Agent Quick-Bootstrap Contract)

如果你是一个运行在独立工作目录中的 Coding Agent，手里**没有任何 Purah 宿主仓库源码**，只需依赖本指南与单文件 SDK `PurahExternalThemeSDK.swift`，即可一次性交付 100% 兼容 Purah 的主题包：

### Step 1 — 选择开发轨道

| 需求特征 | 推荐轨道 | 交付产物 | 是否需要编译 |
| :--- | :--- | :--- | :---: |
| 定制色彩体系、圆角几何、字体与内置字体文件、背景材质、程序化/自定义纹理图、多层内外阴影、多通道描边（含虚线/渐变）、按压形变、轨条工艺 | **Track 1：正交声明式主题包** | 单文件 `*.purahtheme`（JSON）或目录包 `*.purahtheme/`（`theme.json` + `textures/` + `fonts/`） | 否 |
| 在 Track 1 之上，还需要任意程序化矢量装饰、有机几何路径、动态角标、自定义边框轮廓或完全接管特定槽位的表面绘制 | **Track 2：程序化 Swift 主题包** | 独立 Swift Package（`Package.swift` + `PurahExternalThemeSDK.swift` + 渲染器源码），Purah JIT 编译并打包为 `*.purahtheme/`（含 `renderer.dylib`） | 是（宿主自动 JIT 编译） |

### Step 2 — 定位并原样拷贝 `PurahExternalThemeSDK.swift`（仅 Track 2 需要）

按以下优先级获取官方零依赖单文件 SDK：
1. **标准安装路径（首选）**：
   `/Applications/Purah.app/Contents/Resources/ThemeSDK/PurahExternalThemeSDK.swift`
2. **任意安装路径回退（Spotlight Bundle ID 查找）**：
   ```bash
   APP_PATH=$(mdfind "kMDItemCFBundleIdentifier == 'com.rheatin.purah'" | head -n 1)
   cp -p "$APP_PATH/Contents/Resources/ThemeSDK/PurahExternalThemeSDK.swift" Sources/<YourThemeTarget>/
   ```
3. **如果你位于 Purah 主仓库内**：
   `Sources/PurahUI/Resources/PurahExternalThemeSDK.swift`

> **铁律**：必须将 `PurahExternalThemeSDK.swift` **逐字原样**拷入你的 Target 源码目录，**绝对不要删改或重新声明 SDK 中的结构体、枚举或 C-ABI 桥接符号**。

### Step 3 — 安装、导入与官方市场 (`Purah-Market`) 入口

用户或开发者均可在 **Purah 设置 → 市场 (Market) → 主题 (Themes)** 中浏览或导入主题：
- **官方市场一键安装**：Purah 直接拉取 [`rheatin/Purah-Market`](https://github.com/rheatin/Purah-Market) 的 `catalog.json`（`https://raw.githubusercontent.com/rheatin/Purah-Market/main/catalog.json`，国内网络自动通过 `ReleaseMirror` 镜像容灾），下载后校验可选 `sha256` 摘要并直接导入。官方示例主题 **Obsidian Mono**（`themes/obsidian-mono.purahtheme`）即托管于此，可作为 Track 1 投稿参考模板。
- **本地单文件 JSON**：`MyTheme.purahtheme` 或 `MyTheme.json`（或直接选择「粘贴主题 JSON…」）
- **本地资源目录包**：`MyTheme.purahtheme/`（包含 `theme.json`，以及可选的 `textures/`、`fonts/`、`renderer.dylib`）
- **Swift 源码包目录**：包含 `Package.swift` 的目录（宿主会在后台线程自动运行 `swift build -c release`、以 SHA-256 staging 并验证签名与 ABI、打包 `theme.json` + `renderer.dylib` + `textures/` + `fonts/` 为 `.purahtheme/` 安装到 `~/Library/Application Support/Purah/Themes/` 并即时生效）

> **测试隔离提醒**：编写自动化测试验证主题加载或渲染时，请务必使用临时目录与独立的 `UserDefaults(suiteName:)`，切勿向真实用户的 `~/Library/Application Support/Purah/Themes` 写入测试产物。

---

## 1. 微内核架构总览与表面渲染管线

Purah 将所有界面表面抽象为 **5 个标准表面槽位 (`PurahThemeSurfaceSlot`)**：

| 槽位 rawValue | 对应界面元素 | 典型用途 |
| :--- | :--- | :--- |
| `"drawerContainer"` | 抽屉主卡片外框（含复合抽屉、分档卡片与迷你预览舞台） | 贴屏边角几何、主背景、纹理、外阴影与轮廓边饰 |
| `"elevatedCard"` | 抽屉内部凸起子卡片 (`+Z`) | 列表项、分组卡片、数据面板 |
| `"recessedWell"` | 抽屉内部凹陷输入槽/井 (`-Z`) | 搜索框、文本框、代码块凹槽（携带 `isFocused` 状态） |
| `"tactileButton"` | 实体触感按键 (`Keycap`) | 抽屉内主/次按钮、顶栏工具按键（携带 `isHovered`/`isPressed` 状态） |
| `"railBar"` | 屏幕边缘 8pt 物理导轨条 | 导轨条高光、纹理、刻度或自定义装饰 |

对于任意槽位，PurahUI 的渲染管线严格按自底向上的层级合成：

```text
[1] Custom Underlay     ← Track 2 渲染器 makeUnderlay(context:)（仅当该槽位启用 Underlay）
[2] Parametric Base     ← Track 1 背景填充 / backdropMode / 纹理 / 顶光 Sheen / 内外阴影
                          （当 chromeModes[slot] == "replaceAll" 时整层跳过）
[3] Content Layer       ← 宿主与插件的文字、图标、交互控件（始终清晰可交互）
[4] Parametric Strokes  ← Track 1 多通道描边栈（当 chromeModes[slot] 为 "replaceStroke" 或 "replaceAll" 时跳过）
[5] Custom Overlay      ← Track 2 渲染器 makeOverlay(context:)（仅当该槽位启用 Overlay，强制不可拦截点击）
```

**内置主题同等遵守该微内核架构**：例如内置的 `Sheikah Slate` 通过 `surfaceSpec.renderer` 绑定内置渲染器 `"purah.sheikah-runes"`（`ThemeRendererRegistry.isBuiltInRenderer` 禁止外部渲染器冒名覆盖），而其余 3 套内置主题（`Liquid Native`、`Daylight Paper`、`Tactile Studio`）以及官方市场示例主题 `Obsidian Mono`（托管于 `Purah-Market`）则完全由 Track 1 的 `PurahThemeSurfaceSpec` 驱动，零自定义渲染器开销（`renderer == nil` 时宿主 $O(1)$ 跳过，连 `GeometryReader` 都不分配；`ThemeManager` 按 `stateRevision` 对 `PurahSurfaceTokens` 做 $O(1)$ 缓存）。

---

## 2. Track 1：正交声明式主题包 (`.purahtheme` JSON & `.purahtheme/` 目录包)

### 2.1 `PurahThemePack` 顶层结构

| 字段 | 类型 | 必填 | 说明 |
| :--- | :--- | :---: | :--- |
| `schemaVersion` | `Int` | 推荐 `3` | 架构版本号。带完整 `surfaceSpec` 的新主题请使用 `3`（兼容 `1` / `2`）。 |
| `id` | `String` | 是 | 全局唯一标识符（推荐反向域名或 kebab-case，如 `"studio.example.grid-slate"`）。**禁止**与 4 套内置主题 ID 冲突：`liquid-native`、`sheikah-slate`、`daylight-paper`、`tactile-studio`（`obsidian-mono` 现为 `Purah-Market` 官方示例主题）。 |
| `name` | `String` | 是 | 显示名称（非空）。 |
| `author` | `String` | 否 | 作者名，默认 `"Community"`。 |
| `version` | `String` | 否 | 语义化版本号，默认 `"1.0.0"`。 |
| `summary` | `String` | 否 | 一句话主题简介，显示在主题市场卡片中。 |
| `materialPreset` | `String` | 否 | 兼容回退预设：`"liquidGlass"` \| `"frostedTonal"` \| `"mattePaper"` \| `"slateNeon"` \| `"neumorphicSoft"`。当提供显式 `surfaceSpec` 时仅作元数据与兼容回退。 |
| `borderStyle` | `String` | 否 | 兼容回退描边预设：`"refractiveDoubleRim"` \| `"razorHairline"` \| `"bevelTactile"` \| `"runeAccent"` \| `"neumorphicExtruded"`。 |
| `typographyStyle` | `String` | 否 | 基础字形族回退：`"rounded"` \| `"sans"` \| `"monospaced"` \| `"serif"`。 |
| `podAccentPolicy` | `String` | 否 | `"perPod"`（每个模块保留各自强调色）或 `"monochrome"`（全部模块统一使用主题主强调色）。 |
| `geometry` | `PurahThemeGeometry` | 否 | 全局圆角、内边距与基准描边宽度。 |
| `typography` | `PurahThemeTypography` | 否 | 自定义字体族、字距与标题大小写策略。 |
| `surfaceSpec` | `PurahThemeSurfaceSpec` | **强烈推荐** | 正交表面物理规范（材质、纹理、阴影栈、描边栈、按压动力学、导轨工艺、可选自定义渲染器绑定）。 |
| `bundledFonts` | `[String]` | 否 | `.purahtheme/` 目录包内的相对字体路径数组（如 `["fonts/Display-Regular.otf"]`），支持 `.ttf` / `.otf` / `.ttc` / `.otc`。 |
| `customizableSettings` | `[PurahThemeSettingDescriptor]` | 否 | 自定义用户在「触感与材质微调器」中可见的滑块列表。 |
| `usesSystemSemanticPalette` | `Bool` | 否 | 默认 `false`。设为 `true`（如内置 `liquid-native`）时，允许宿主使用 macOS 动态系统语义色，避免硬编码判断主题 ID。 |
| `dark` | `PurahThemeVariant?` | 至少提供一个 | 深色模式配色与终端色板。若省略 `light`，主题会自动锁定为纯深色（`fixedAppearanceMode = .dark`）。 |
| `light` | `PurahThemeVariant?` | 至少提供一个 | 浅色模式配色与终端色板。若省略 `dark`，主题会自动锁定为纯浅色（`fixedAppearanceMode = .light`）。 |

### 2.2 `dark` / `light` 变体 (`PurahThemeVariant`)

所有十六进制色值支持 `#RGB`、`#RRGGBB`、`#RRGGBBAA`（导入时会严格校验每个颜色，非法色值会抛出 `invalidHexColor`）：

| 字段 | 类型 | 说明 |
| :--- | :--- | :--- |
| `surface0Hex` ~ `surface4Hex` | `String` | 5 级表面阶梯色：`surface0`（最底层设置画布）→ `surface1`（主容器）→ `surface2`（抬升卡片）→ `surface3`（凹陷控件/次级层）→ `surface4`（最高阶强调层）。 |
| `drawerFillHex` / `drawerFillOpacity` | `String` / `Double` | 抽屉主卡片底色与不透明度（`0.0...1.0`；`opaqueMatte` 建议 `0.95...1.0`）。 |
| `cardFillHex` / `cardFillOpacity` | `String` / `Double` | 抽屉内抬升子卡片底色与不透明度。 |
| `controlFillHex` / `controlFillOpacity` | `String` / `Double` | 普通控件底色与不透明度。 |
| `controlElevatedFillHex` / `controlElevatedFillOpacity` | `String` / `Double` | 凸起按键/胶囊底色与不透明度。 |
| `hairlineBorderHex` / `hairlineBorderOpacity` | `String` / `Double` | 主发丝线描边基准色与不透明度（供 `colorRole: "border"` 使用）。 |
| `specularBorderHex` / `specularBorderOpacity` | `String` / `Double` | 顶缘/斜角高光描边基准色与不透明度（供 `colorRole: "specularWhite"` / `"specularLight"` 使用）。 |
| `primaryInkHex` / `secondaryInkHex` | `String` | 主文本色 / 次级说明文字色。 |
| `primaryAccentHex` | `String` | 主题全局主强调色。 |
| `warningAccentHex` / `dangerAccentHex` / `successAccentHex` | `String` | 语义状态色（警告 / 危险 / 成功）。 |
| `auroraEnabled` / `auroraStrength` | `Bool` / `Double` | 是否在抽屉边缘叠加柔和的模块极光晕染及其强度（`0.0...1.0`）。 |
| `glowEnabled` / `glowStrength` | `Bool` / `Double` | 是否启用发光强度参数（同步透传到渲染上下文 `context.glowStrength`）。 |
| `shadowOpacity` / `shadowRadius` | `Double` | 传统阴影基准参数（用于回退或预览卡片）。 |
| `podPalette` | `[String: String]` | 可选的 10 大内置模块专属调色板，键名为：`"ai"`, `"calendar"`, `"clipboard"`, `"shelf"`, `"vitals"`, `"music"`, `"notes"`, `"scripts"`, `"terminal"`, `"todo"`。未指定的模块回退到插件清单默认色。 |
| `terminal` | `PurahThemeTerminalPalette` | 内置终端调色板：`foregroundHex`、`caretHex`、`selectionHex`、`ansi16Hex`（16 个标准 ANSI 颜色，不足时安全回退）。 |

### 2.3 几何与排版 (`geometry`、`typography`、`bundledFonts`)

#### `PurahThemeGeometry`
- `drawerOuterRadius`（默认 `10`）：复合抽屉外侧悬浮圆角（贴屏一侧由宿主自动归零为直角）。
- `steppedOuterRadius`（默认 `8`）：分档单行芯片卡悬浮圆角。
- `drawerPadding`（默认 `10`）：抽屉内边距。
- `cardRadius`（默认 `8`）：内部凸起卡片圆角。
- `controlRadius`（默认 `6`）：内部按键与输入槽圆角。
- `borderWidth`（默认 `0.8`）：基准描边线宽（单位 pt）。

#### `PurahThemeTypography`
- `displayFontFamily`: `String?` — 标题字体名（同时支持系统别名 `"New York"` / `"SF Mono"` / `"SF Pro"` / `"SF Pro Rounded"`、已安装系统字体或 `bundledFonts` 中的 Family Name 或 CoreText PostScript Name）。
- `bodyFontFamily`: `String?` — 正文字体族名。
- `monoFontFamily`: `String?` — 等宽数字/代码字体族名。
- `cjkFontFamily`: `String?` — 中日韩环境下的优先字体族名（非空且已安装时在 CJK 语言下优先选用）。
- `titleTracking`: `Double` — 标题字距，自动钳制在 `[-1.0, 4.0]`（默认 `0.0`）。
- `labelTracking`: `Double` — 分区标签字距，自动钳制在 `[-1.0, 4.0]`（默认 `0.2`）。
- `uppercaseSectionLabels`: `Bool` — 是否将设置页与分区小标题强制大写（默认 `false`）。

#### `bundledFonts`
在 `.purahtheme/` 目录包中可将开源或拥有分发许可的字体放入 `fonts/` 目录，并在 `theme.json` 中声明：
```json
"bundledFonts": [
  "fonts/MyDisplay-Bold.otf",
  "fonts/MyBody-Regular.ttf"
]
```
宿主在导入或激活该主题时，会通过 `PurahFontResolver` 幂等地调用 `CTFontManagerRegisterFontsForURL(..., .process, nil)` 在进程内注册字体，随后在 `typography` 中填写该字体的 Family Name 或 CoreText PostScript Name（`kCTFontNameAttribute` / `kCTFontFamilyNameAttribute`）均可生效。

---

### 2.4 正交表面规范 (`surfaceSpec` / `PurahThemeSurfaceSpec`)

这是 Track 1 的核心控制面，所有维度彼此正交、可任意组合：

#### 1) 基底与光学属性
| 字段 | 类型 / 可选值 | 默认值 | 说明 |
| :--- | :--- | :---: | :--- |
| `backdropMode` | `"hudGlass"` \| `"frostedMaterial"` \| `"opaqueMatte"` | `"hudGlass"` | `hudGlass`：原生窗口后实时高斯模糊（`NSVisualEffectView`）；`frostedMaterial`：柔和磨砂半透材质；`opaqueMatte`：完全不透明实体质感（无背景模糊，适合纸张、金属、漆面、黑板等材质）。 |
| `topLightSheenStrength` | `Double` (`0.0...1.0`) | `0.42` | 左上到右下的全局顶部环境光斜向光泽强度。设为 `0.0` 可得到纯平面无高光表面。 |
| `sheenSpecularCrispness` | `Double` (`0.0...1.0`) | `0.42` | 顶光高光带的锐利程度；`>= 0.72` 时会呈现类似拉丝金属的窄亮带高光。 |
| `recessedFillStyle` | `"darkenedCutout"` \| `"tintedSameSurface"` | `"darkenedCutout"` | 凹陷槽底色策略：`darkenedCutout` 使用更深的凹槽挖空色；`tintedSameSurface` 与母体同色系，依靠内阴影区分凹陷（适合一体成型压模质感）。 |
| `hudPillElevated` | `Bool` | `false` | 顶栏徽标/胶囊是否采用高对比浮起处理。 |

#### 2) 表面纹理 (`texture`: `PurahSurfaceTextureSpec`)
| 字段 | 类型 / 可选值 | 默认值 | 说明 |
| :--- | :--- | :---: | :--- |
| `generator` | `"none"` \| `"uniformGaussian"` \| `"anisotropicLinear"` \| `"organicFiber"` \| `"cellularEtch"` | `"none"` | 宿主内置的 128×128 确定性无缝程序化纹理生成器：`uniformGaussian`（细腻颗粒/微磨砂）、`anisotropicLinear`（水平拉丝金属感）、`organicFiber`（有机纤维/纸肌理）、`cellularEtch`（蚀刻石板/岩纹）。 |
| `assetRelativePath` | `String?` | `null` | 可选，指向 `.purahtheme/` 目录包内的自定义无缝平铺纹理图（如 `"textures/grain.png"`，支持 PNG/JPEG/WebP 等 ImageIO 格式）。存在且可读时优先于 `generator`，并由 `PurahMaterialTextureCache` 在受控 `NSCache`（最多 32 项 / 48 MB，含 URL 记忆化）中缓存。 |
| `intensity` | `Double` (`0.0...1.0`) | `0.0` | 纹理混合强度。对于自定义 `assetRelativePath` 直接作为不透明度；对于内置程序化纹理会按极性与混合模式自动校准光学透明度。 |
| `scale` | `Double` (`0.5...2.0`) | `1.0` | 平铺缩放倍率（按 `2.0 / scale` Retina 基准平铺）。 |
| `blendMode` | `"overlay"` \| `"softLight"` \| `"multiply"` \| `"screen"` | `"overlay"` | 纹理叠合混合模式。 |

#### 3) 多层阴影栈 (`PurahShadowLayerSpec`)
`surfaceSpec` 为各槽位提供 6 组独立有序的阴影数组，均接受 `[PurahShadowLayerSpec]`：
- `drawerOuterShadows` — 抽屉整体外部投影
- `cardOuterShadows` — 凸起卡片外部投影（通过独立同级形状渲染，双向光影不会相互污染）
- `cardInnerShadows` — 凸起卡片内部缓冲光影（严格裁剪在卡片内）
- `wellOuterShadows` — 凹陷槽外部投影
- `wellInnerShadows` — 凹陷槽内部刻蚀阴影（严格裁剪在槽内）
- `buttonOuterShadows` — 实体按键外部投影

每个 `PurahShadowLayerSpec` 包含：

| 字段 | 类型 / 可选值 | 默认值 | 说明 |
| :--- | :--- | :---: | :--- |
| `colorRole` | `"ambientDark"` \| `"specularLight"` \| `"primaryInk"` \| `"accent"` \| `"customHex"` | `"ambientDark"` | 阴影色彩语义来源。 |
| `customHex` | `String?` | `null` | 当 `colorRole == "customHex"` 时使用的自定义十六进制色值。 |
| `opacity` | `Double` (`0.0...1.0`) | `0.25` | 阴影不透明度。 |
| `radius` | `CGFloat` (`>= 0`) | `4.0` | 模糊半径。**设为 `0` 时启用零模糊硬边偏移投影**（不施加极性柔化衰减，可直接表达印刷硬影或平面几何叠层）。 |
| `x` / `y` | `CGFloat` | `0.0` / `1.5` | 阴影水平与垂直偏移量（pt）。 |

#### 4) 多通道描边栈 (`PurahStrokePassSpec`)
`surfaceSpec` 为 4 个容器槽位提供有序描边通道数组 `[PurahStrokePassSpec]`（按数组顺序由底向上叠加）：
- `drawerStrokes`
- `cardStrokes`
- `wellStrokes`
- `buttonStrokes`

每个 `PurahStrokePassSpec` 包含：

| 字段 | 类型 / 可选值 | 默认值 | 说明 |
| :--- | :--- | :---: | :--- |
| `colorRole` | `"border"` \| `"specularWhite"` \| `"primaryInk"` \| `"accent"` \| `"customHex"` | `"border"` | 描边色彩来源。 |
| `customHex` | `String?` | `null` | 当 `colorRole == "customHex"` 时生效。 |
| `width` | `CGFloat` (`>= 0`) | `1.0` | 描边线宽（pt）。 |
| `inset` | `CGFloat` | `0.0` | 向内缩进距离（pt），支持正值做双线/内框，或负值做外缘接触线。 |
| `gradientMode` | `"uniform"` \| `"topDownSpecular"` \| `"diagonalPillow"` \| `"topBottomContact"` | `"uniform"` | `uniform`：纯色全周描边；`topDownSpecular`：顶部高光向下衰减；`diagonalPillow`：左上高光至右下暗边斜向渐变（按键按下时自动翻转）；`topBottomContact`：底边接触阴影/高光唇边。 |
| `primaryOpacity` | `Double` (`0.0...1.0`) | `1.0` | 起始端（或纯色模式）不透明度。 |
| `secondaryOpacity` | `Double` (`0.0...1.0`) | `1.0` | 终止端不透明度（用于渐变模式）。 |
| `dashPattern` | `[CGFloat]` | `[]` | 可选虚线样式数组（如 `[4.0, 2.5]`），为空数组时绘制实线。 |

#### 5) 触感按压动力学 (`kinematics`: `PurahPressKinematicsSpec`)
控制 `TactileButtonStyle` 与交互卡片在悬停/按下时的物理形变反馈：
- `hoverScale`（`0.90...1.15`，默认 `1.0`）：悬停缩放系数。
- `pressScale`（`0.85...1.05`，默认 `0.965`）：按下缩放系数。
- `pressOffsetX`（`-6.0...6.0`，默认 `0.0`）：按下水平位移（pt）。
- `pressOffsetY`（`-6.0...6.0`，默认 `0.6`）：按下垂直位移（pt）。
- `hoverBorderBoost`（`0.0...1.0`，默认 `0.32`）：悬停时描边/边框的强化幅度。

#### 6) 边缘导轨条工艺 (`railBar`: `PurahRailBarFinishSpec`)
控制 8pt 边缘导轨条的内置材质细节：
- `leadingHighlightOpacity`（`0.0...1.0`，默认 `0.45`）：迎光侧高光边不透明度。
- `trailingShadowOpacity`（`0.0...1.0`，默认 `0.14`）：背光侧阴影边不透明度。
- `centerCreaseOpacity`（`0.0...1.0`，默认 `0.0`）：纵向中心刻线不透明度。
- `tickInterval`（`>= 0`，默认 `0.0`）：横向刻度间距（pt）；设为 `0` 关闭刻度。
- `tickOpacity`（`0.0...1.0`，默认 `0.0`）：横向刻度线不透明度。
- `innerPillowHighlightOpacity`（`0.0...1.0`，默认 `0.38`）：内部柔光枕形高光不透明度。

#### 7) 自定义微调滑块 (`customizableSettings`: `[PurahThemeSettingDescriptor]`)
若省略，宿主会自动展示 5 个默认滑块。你也可以显式指定数组，每个对象包含 `key`、`title`、`minValue`、`maxValue`、`step`。可用的 `key` 枚举值为：
`"grainIntensity"`, `"topLightSheenStrength"`, `"elevatedSpecularStrength"`, `"recessedInnerShadowStrength"`, `"drawerFillOpacity"`, `"auroraStrength"`, `"glowStrength"`, `"borderWidth"`。

### 2.5 `.purahtheme/` 资源目录包结构与安全约束

当主题需要自定义平铺纹理、捆绑字体或自定义渲染器时，组织为一个以 `.purahtheme` 结尾的目录：

```text
StudioGrid.purahtheme/
├── theme.json                 # 必填，PurahThemePack 清单（<= 2 MB）
├── textures/
│   └── fine-weave.png         # 可选，在 surfaceSpec.texture.assetRelativePath 引用
├── fonts/
│   └── StudioSans-Medium.otf  # 可选，在 bundledFonts 数组引用
└── renderer.dylib             # 可选，Track 2 编译产物（仅程序化主题需要）
```

**安全校验硬约束（`ThemePackStore` 强制执行）**：
- 单个 JSON 清单大小 `<= 2,000,000` 字节（2 MB）。
- 整个 `.purahtheme/` 目录包总大小 `<= 20,000,000` 字节（20 MB），文件总数 `<= 64`。
- 所有相对路径（`assetRelativePath`、`bundledFonts`）禁止以 `/` 或 `~` 开头，禁止包含 `\`、`.`、`..` 或 NUL 字节，且禁止任何指向包目录外部的符号链接（触发 `unsafeBundlePath` 拒绝导入）。

### 2.6 最小风格中性 Track 1 示例 (`theme.json`)

以下示例展示了一个结构完整的双极性声明式主题骨架（极简网格卡片 + 硬边偏移投影 + 虚线辅助框）：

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

## 3. Track 2：程序化 Swift 主题包 (`Package.swift` + `PurahExternalThemeSDK.swift`)

当你需要超越参数化配置，使用 SwiftUI `Canvas`、`Path`、`Shape` 或 CoreGraphics 绘制任意矢量装饰、有机轮廓或完全自定义槽位视觉时，使用 Track 2 创建独立的 Swift Package。

### 3.1 目录结构与 `Package.swift`

```text
MyCustomTheme/
├── Package.swift
├── theme.json                              # 可选；也可直接通过 renderer.themePackJSON 内嵌
├── textures/                               # 可选，JIT 安装时自动拷入最终 .purahtheme/ 包
├── fonts/                                  # 可选，JIT 安装时自动拷入最终 .purahtheme/ 包
└── Sources/
    └── MyCustomTheme/
        ├── PurahExternalThemeSDK.swift     # 从 Purah 原样拷贝，严禁修改
        └── MyCustomThemeRenderer.swift     # 你的渲染器与 @_cdecl 导出
```

`Package.swift` 必须声明为 `.dynamic` 动态库，且**不引入任何 Purah 宿主包依赖**：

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

### 3.2 `PurahExternalThemeRenderer` 协议

`PurahExternalThemeSDK.swift` 定义了零依赖协议：

```swift
@MainActor
public protocol PurahExternalThemeRenderer: Sendable {
    associatedtype UnderlayView: View = EmptyView
    associatedtype OverlayView: View = EmptyView

    /// 唯一渲染器 ID，必须与 surfaceSpec.renderer.rendererId 完全一致
    nonisolated var id: String { get }

    /// 可选的内嵌 PurahThemePack JSON；返回 nil 时宿主自动读取包根目录下的 theme.json
    nonisolated var themePackJSON: String? { get }

    /// 声明哪些槽位需要调用 makeUnderlay(context:)
    nonisolated var underlaySlots: Set<PurahExternalSurfaceSlot> { get }

    /// 声明哪些槽位需要调用 makeOverlay(context:)
    nonisolated var overlaySlots: Set<PurahExternalSurfaceSlot> { get }

    @ViewBuilder func makeUnderlay(context: PurahExternalSurfaceContext) -> UnderlayView
    @ViewBuilder func makeOverlay(context: PurahExternalSurfaceContext) -> OverlayView
}
```

### 3.3 `PurahExternalSurfaceContext` 渲染上下文与 `PurahExternalDrawerShape`

每次创建或上下文变化时，宿主将 `PurahExternalSurfaceContext` 注入你的视图构建函数：

| 属性 | 类型 | 说明 |
| :--- | :--- | :--- |
| `themeId` | `String` | 当前激活主题的 `id`。 |
| `slot` | `PurahExternalSurfaceSlot` | 当前渲染的表面槽位（`.drawerContainer` / `.elevatedCard` / `.recessedWell` / `.tactileButton` / `.railBar`）。 |
| `width` / `height` / `size` | `CGFloat` / `CGSize` | 表面当前逻辑尺寸（经宿主 `0.5pt` 量化去抖）。 |
| `cornerRadius` | `CGFloat` | 当前槽位的目标圆角半径。 |
| `edge` | `PurahExternalScreenEdge?` | 抽屉贴靠的屏幕物理边缘（`.left` / `.right` / `.top` / `.bottom` / `nil`）。 |
| `isDark` | `Bool` | 当前有效外观极性（深色为 `true`，浅色为 `false`）。 |
| `isHovered` / `isPressed` / `isFocused` | `Bool` | 当前交互态标志（例如按钮悬停/按下、输入框聚焦）。 |
| `accentColor` / `accentColorHex` | `Color` / `String` | 当前模块或主题的强调色。 |
| `primaryInkColor` / `primaryInkHex` | `Color` / `String` | 当前主文本墨色。 |
| `surfaceFillColor` / `surfaceFillHex` | `Color` / `String` | 当前槽位的背景填充色。 |
| `borderColor` / `borderColorHex` | `Color` / `String` | 当前主题的基准描边色。 |
| `borderWidth` | `CGFloat` | 当前基准线宽（已响应用户微调覆盖）。 |
| `glowStrength` | `Double` | 当前有效发光强度。 |
| `seed` | `UInt64` | 宿主基于 `themeId:slot` 生成的确定性 FNV-1a 种子，用于可复现的程序化矢量细节。 |
| `params` | `[String: String]` | 来自 `theme.json` 中 `surfaceSpec.renderer.params` 的任意自定义键值对。 |
| `drawerShape` | `PurahExternalDrawerShape` | 与 Purah 物理贴屏几何完全一致的 `InsettableShape`：贴屏一侧角半径自动为 `0pt` 直角，悬浮一侧采用 `cornerRadius`。 |

> **贴屏角法则**：在 `.drawerContainer` 槽位绘制自定义边框或底衬时，务必使用 `context.drawerShape`（或根据 `context.edge` 跳过贴屏侧圆角/角标），确保抽屉贴靠屏幕物理边框的一侧严丝合缝，绝不在贴屏侧出现圆角缺口或多余装饰。

### 3.4 绑定渲染器与 `chromeModes` (`PurahThemeRendererBinding`)

在 `theme.json`（或 `themePackJSON`）的 `surfaceSpec.renderer` 中将主题与渲染器绑定：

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

三种 `chromeModes` 语义：
- `"augment"`（默认）：保留宿主完整的 Track 1 填充、阴影与描边，在其下/上叠加自定义 `Underlay` / `Overlay`。
- `"replaceStroke"`：保留 Track 1 背景填充、材质纹理与阴影，**跳过**宿主的 `PurahStrokeStackOverlay` 参数化描边，由你的 `Overlay` 完全负责轮廓描边。
- `"replaceAll"`：对指定槽位**跳过**宿主的参数化背景、纹理、阴影与描边，完全由你的 `Underlay` + `Overlay` 接管表面绘制（仅保留内部文字与交互内容层）。

### 3.5 C-ABI v1 符号表与最小导出示例

宿主 `ThemeDynamicLoader` 在加载 `.dylib` 时遵循 C-ABI v1（`PurahThemeABI.current == "1"`）：

| `@_cdecl` 符号名 | 桥接方法 (`PurahExternalThemeBridge`) | 必填性 | 作用 |
| :--- | :--- | :---: | :--- |
| `purahThemeABIVersion` | `.abiVersion()` | **必填** | 返回 C 字符串 `"1"`，不匹配时拒绝加载。 |
| `purahThemeRendererId` | `.rendererId(renderer)` | **必填** | 返回渲染器唯一 ID，匹配 `renderer.rendererId`。 |
| `purahThemePackJSON` | `.themePackJSON(renderer)` | 可选 | 返回内嵌 `PurahThemePack` JSON；省略或返回 `nil` 时宿主读取包目录内的 `theme.json`。 |
| `purahThemeSupportedUnderlaySlotsMask` | `.underlayMask(renderer)` | 可选 | 返回 Underlay 槽位位掩码（`UInt32`）；不导出则默认启用全部槽位。 |
| `purahThemeSupportedOverlaySlotsMask` | `.overlayMask(renderer)` | 可选 | 返回 Overlay 槽位位掩码（`UInt32`）；不导出则默认启用全部槽位。 |
| `purahThemeCreateSurfaceUnderlayView` | `.createUnderlayView(renderer, json:)` | 与 Overlay 至少导出其一 | 根据初始上下文 JSON 创建 Underlay 托管 `NSView` 指针。 |
| `purahThemeCreateSurfaceOverlayView` | `.createOverlayView(renderer, json:)` | 与 Underlay 至少导出其一 | 根据初始上下文 JSON 创建 Overlay 托管 `NSView` 指针。 |
| `purahThemeUpdateSurfaceView` | `.updateView(viewPtr, json:)` | **强烈推荐** | 将量化后的新上下文 JSON 就地推送给已挂载视图，避免重建 `NSView`。 |

> **说明**：只绘制 Overlay（或只绘制 Underlay）的标准主题通常导出 **6 个** `@_cdecl` 符号（`ABIVersion`、`RendererId`、`PackJSON`、对应方向的 `SlotsMask`、`CreateSurface...View`、`UpdateSurfaceView`；若同时导出另一侧掩码则为 7 个，同时绘制 Underlay 与 Overlay 则共导出全部 8 个符号）。外部渲染器禁止冒用内置渲染器 ID（如 `"purah.sheikah-runes"`），否则会被 `ThemeRendererRegistry.isBuiltInRenderer` 拒绝加载（`cannotShadowBuiltInRenderer`）。宿主还会按槽位与层级检查 `rendersCustomChrome(for:placement:)`，并通过 `.id("\(renderer.id):\(slot.rawValue):\(placement)")` 保证切换不同渲染器主题时 SwiftUI 视图身份完全隔离。

以下为风格中性的最小程序化渲染器模板：

```swift
import SwiftUI
import AppKit

struct CornerFrameRenderer: PurahExternalThemeRenderer {
    nonisolated var id: String { "example.neutral.corner-frame" }
    nonisolated var themePackJSON: String? { nil } // 使用同目录 theme.json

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

### 3.6 代码签名、SHA-256 Staging 与进程内热替换说明
- `ThemeDynamicLoader` 在加载外部 `.dylib` 前，会先按 **SHA-256 `copy → hash → move`** 流程将其暂存为只读（`0o444`）内容寻址镜像（`tmp/purah-theme-dylibs/<sha256>.dylib`），防止 TOCTOU 篡改，随后通过 `SecStaticCodeCheckValidity` 校验代码签名再执行 `dlopen(..., RTLD_NOW | RTLD_LOCAL)`。通过 Purah 内置 JIT 编译（`swift build -c release`）生成的动态库会自动附带有效签名；若手工分发预编译 `.purahtheme/renderer.dylib`，请确保已签名（例如 `codesign --force --sign - renderer.dylib` 或使用开发者证书签名）。
- 为保护 Swift 运行时类型元数据安全，宿主永不对已加载的 `.dylib` 调用 `dlclose`。卸载主题会立即从 `ThemeRendererRegistry` 注销渲染器；如果同一主题在原路径替换了新 SHA-256 的 `renderer.dylib`，加载器会返回 `ThemeDynamicLoadError.restartRequired`，重启 Purah 后新镜像即生效。

---

## 4. 性能、人机工学与无障碍红线 (Mandatory Guardrails)

1. **零后台空转 CPU（严禁常驻动画循环）**：
   - **严禁**在静态表面渲染器（`makeUnderlay` / `makeOverlay`）中使用 `TimelineView(.animation)`、`Timer.publish` 或无限循环动画（`.repeatForever`）。表面装饰必须是按需重绘的纯静态 `Canvas` / `Shape` / `Path`。
2. **确定性程序化随机（严禁帧间抖动）**：
   - 若你的矢量路径包含程序化微扰、纹理点阵或装饰变化，**必须**以 `context.seed`（可结合槽位稳定维度）驱动确定性伪随机生成器（如 SplitMix64 / LCG）。绝对不要在 `body` 或 `Canvas` 闭包中调用 `Double.random` 或 `UUID()`，否则每次悬停或状态切换都会导致边框跳变闪烁。
3. **100% 零阻挡点击穿透与 0.5pt 量化防抖**：
   - 宿主会将所有外部渲染器视图包裹在 `PassThroughThemeHostContainerView` 中（`hitTest(_:)` 恒返回 `nil`，`intrinsicContentSize` 为 `noIntrinsicMetric`），并在 SwiftUI 层强制附加 `.allowsHitTesting(false)`。
   - 宿主通过 `quantizedForABI()` 将 `width`、`height` 与 `cornerRadius` 按 `0.5pt` 量化并比对上次下发的上下文，重复或亚像素（`< 0.25pt`）布局迭代触发 **`0` 次** C-ABI 更新。请勿在渲染器中放置交互控件或手势识别器。
4. **双极性 WCAG 对比度与信息可读性**：
   - 无论深色还是浅色变体，`primaryInkHex` 相对 `drawerFillHex` / `cardFillHex` 的对比度必须 `>= 4.5:1`（推荐 `>= 7:1`）；`secondaryInkHex` 与 `primaryAccentHex` 对比度应 `>= 3.0:1`（推荐 `>= 4.5:1`）。
   - `terminal.ansi16Hex` 必须针对同极性的 `drawerFillHex` 保持清晰可读。
   - 若主题天生属于单极性美学（如纯暗夜或纯宣纸），请只声明该极性并将另一极性设为 `null`（宿主自动锁定外观），不要为了凑数而塞入低对比度的半成品变体。
   - Overlay 装饰应集中在边框、角部或极低透明度区域，严禁遮挡抽屉内部文字、按钮或状态图标。

---

## 5. 发布前自检清单 (Pre-Flight Verification Checklist)

1. **[ ] JSON 与色值校验**：`id` 非空且不与 4 套内置主题（`liquid-native`、`sheikah-slate`、`daylight-paper`、`tactile-studio`）冲突；所有十六进制颜色格式合法；所有 `assetRelativePath` 与 `bundledFonts` 均为合法安全相对路径且文件真实存在。投稿至 `Purah-Market` 时请额外运行 `python3 scripts/validate_catalog.py` 核对 `sha256`。
2. **[ ] 资源体积合规**：单文件 JSON `<= 2 MB`；`.purahtheme/` 目录包总大小 `<= 20 MB` 且文件数 `<= 64`。
3. **[ ] 双极性 / 单极性可读性**：在 Dark 与 Light 模式下分别检查正文、次级文字、强调色、凹陷输入框、按键以及终端 ANSI 16 色的可读性。
4. **[ ] 贴屏与缩放检查**：在 Left / Right 边缘以及最小高度与拉伸高度下，确认 `drawerShape` 贴屏侧保持干净直角、无裁切错位。
5. **[ ] Track 2 编译与符号检查**（如适用）：独立执行 `swift build -c release` 零报错通过；`nm -gU` 可见导出符号；不包含 `TimelineView`、后台 `Timer` 或非确定性随机数。
6. **[ ] 环境零污染**：所有本地测试均使用临时目录，未改动真实用户的 `~/Library/Application Support/Purah`。
