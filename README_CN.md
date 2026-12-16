<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/Purah-icon-macOS-1024.png">
  <img src="assets/Purah-icon-macOS-1024.png" width="128" height="128" alt="Purah App Icon" />
</picture>

# Purah (普尔亚)
### macOS 物理边缘磁吸导轨 · 环境人机工学内核

[![Swift 6.0](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://apple.com/macos)
[![60 / 120 FPS Waveform](https://img.shields.io/badge/Waveform-60%20%2F%20120%20FPS-147EFB?style=flat-square&logo=apple&logoColor=white)](https://developer.apple.com/documentation/quartzcore)
[![Zero Block Click-Through](https://img.shields.io/badge/Windowing-Zero--Block%20Click--Through-success?style=flat-square)](https://github.com)
[![License MIT](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](LICENSE)

<br />

[**English**](README.md) &nbsp;|&nbsp; 简体中文

</div>

---

<br />

### 💡 什么是 Purah (普尔亚)？

**Purah (普尔亚)** 是一款超轻量的 macOS 桌面环境交互内核。平时它以细微的环境色条静谧贴附在屏幕物理最边缘，当鼠标滑向屏幕边框时，对应模块以自然的物理共面动效从屏幕边缘向中央平滑弹开。

Purah 纯粹驻留后台运行，不占据 Dock 栏，不抢夺输入焦点，并保证抽屉之外的透明区域对下层窗口与代码编辑器 **100% 穿透点击**。

---

### 🎬 真机动效

十三段真实录屏，没有一张 Mockup，也没有动效渲染稿。每一段都是在 1470 × 956 的屏幕上录下的线上版本。

<table>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/12-ai-action.gif" width="400" alt="AI 助手用一句话起草日程" />
      <br />
      <sub><b>AI · 一句话成事</b><br />模型只提议，卡片写清楚保存后会是什么。</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/13-ai-polish.gif" width="400" alt="AI 润色的逐词对比" />
      <br />
      <sub><b>AI · 逐词对比</b><br />改过的每一处都标出来，你想说的原意不会丢。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/02-ai.gif" width="400" alt="在终端输入 ?? 生成命令" />
      <br />
      <sub><b>终端 · <code>??</code></b><br />描述任务，Purah 写出命令，从不替你执行。</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/03-scripts.gif" width="400" alt="脚本跑道用一句话起草 zsh 脚本" />
      <br />
      <sub><b>脚本 (Scripts)</b><br />描述一句话，得到一条脚本，逐行过目再保存。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/01-music.gif" width="400" alt="屏幕边缘的音乐波形" />
      <br />
      <sub><b>音乐 (Music)</b><br />60 / 120 FPS ProMotion 实时音柱，跟随系统音频与正在播放律动。</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/11-vitals.gif" width="400" alt="体征进程洞察" />
      <br />
      <sub><b>体征 (Vitals)</b><br />CPU、内存、温度、磁盘、电量，以及谁在消耗机器。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/04-clipboard.gif" width="400" alt="剪贴板的历史与搜索" />
      <br />
      <sub><b>剪贴板 (Clipboard)</b><br />颜色格式、JSON 美化、模糊搜索，一触即得。</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/05-notes.gif" width="400" alt="便签的实时 Markdown 编辑器" />
      <br />
      <sub><b>便签 (Notes)</b><br />边写边渲染的 Markdown，落笔即存。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/06-shelf.gif" width="400" alt="暂存把文件归拢成压缩包" />
      <br />
      <sub><b>暂存 (Shelf)</b><br />两个文件夹拖在一起，收拢、打包、发送。</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/08-calendar.gif" width="400" alt="日历的下一个会议与一键加入" />
      <br />
      <sub><b>日历</b><br />下一个会议：距离、时间、一键 Join。</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/10-sculptor.gif" width="400" alt="导轨塑形器把三个 pod 拖成一层" />
      <br />
      <sub><b>导轨塑形器</b><br />分层的三个 pod，拖到一起就是一层。</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/07-alerts.gif" width="400" alt="呼吸信标提醒动效" />
      <br />
      <sub><b>提醒 · 呼吸信标</b><br />贴在 pod 旁边、持续双闪的实体药丸。</sub>
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center" valign="top">
      <img src="assets/demos/09-toast.gif" width="400" alt="从屏幕下沿浮起的提醒 Toast" />
      <br />
      <sub><b>提醒 Toast</b><br />事件开始时，屏幕下沿浮起一枚胶囊。</sub>
    </td>
  </tr>
</table>

---

### ✨ 核心特性

- **⚡️ 零阻挡点击穿透**：未唤出卡片的透明空间完全传递点击事件，绝不遮挡底层应用、访达或 IDE 的正常操作。
- **🎛 纯物理边框滑出动效**：卡片从屏幕边缘向中央平滑滑出，收回时利落归入黑边，无残影虚化。
- **🧱 统一三层弹性导轨引擎**：支持将任意模块像文件夹一样折叠成堆叠 (Stack)，拥挤页面可选开启动态呼吸弹性压缩 (Dynamic Breathing)，并通过多页空间 (Pagination) 与边缘传送门从容容纳海量组件。
- **📐 1:1 桌面实时导轨塑形器 (`⌃⌥E`)**：直接在桌面真实边框上实时塑形、自由拉伸、堆叠/解包、跨屏幕边缘和跨分页拖拽重排所有模块。
- **💾 完整配置备份与还原**：支持将完整工作区布局、全局快捷键与各插件偏好设置一键导出/导入为便携 JSON 文件，并支持一键恢复出厂设置。
- **💻 边缘交互终端**：基于 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 打造的多标签页常驻后台终端，具备完整 VT100/Xterm 仿真、一键 `cd` 追踪访达最前端目录、实时字体缩放与 Starship / Nerd Font 支持。
- **🌊 60 / 120 FPS ProMotion 流体音柱**：纯 Core Animation (`CALayer`) 与 `CADisplayLink` 驱动的边缘频谱，内置三频带巴特沃斯节奏 DSP、CoreAudio 输出延迟自动补偿及按需功耗门控。
- **🎨 双轨主题微内核与 Purah Market**：默认内置 4 套主题（**Liquid Native**、**Sheikah Slate**、**Daylight Paper**、**Tactile Studio**），采用 O(1) 版本缓存表面令牌；内置接入官方 [**Purah-Market**](https://github.com/rheatin/Purah-Market) 市场（提供 **Obsidian Mono** 示例主题、国内镜像自动容灾与 SHA-256 校验）。
- **🔔 三种提醒动效**：`信标条`（贴在 pod 旁边、带色调的短药丸条持续双闪）、`声呐涟漪`（三道错峰扩散的胶囊波纹）、`微光光晕`（缓慢柔和的环境光晕）。全部是渲染服务端的 Core Animation，提醒中的导轨只占约 0.01% CPU，而不是每帧重绘 SwiftUI；提醒时导轨画布会略微加宽，让光晕自然衰减，而不是被窗口边缘切出一条硬边。
- **🖥 多显示器动态跟随**：自动跟随鼠标所在显示器，并在屏幕物理拼接缝隙处自动防误触。

---

### 🧩 内置插件模块 (10 大内置插件)

| 插件模块 | 图标 | 功能简介 |
| :--- | :---: | :--- |
| **AI** | `sparkles` | 多模型 AI 工作台，原生支持端侧 Apple Intelligence (`FoundationModels`)、本地 CLI Agent (`claude`、`pi`、`codex` 及自定义工具) 与 OpenAI / Anthropic / Ollama HTTP API。支持最前端文本/选区即时捕获、50/50 分割拖拽区（新会话 vs 追加上下文）、内联 Diff 润色、自定义角色提示词、内置本地文件 Skill 及 MCP 服务器联动。拆解后的角色 chip 可直接在行内作答；回答超出 chip 高度时，悬停即可在悬浮面板里读完全文，不会只剩一个省略号。 |
| **体征 (Vitals)** | `waveform.path.ecg` | 深度 Darwin / IOKit 硬件遥测，提供统一 2x2 概览网格（CPU 用户态/系统态/负载、显卡、内存应用/联动/压缩/交换、电池健康度与循环）、机器信息行（芯片、核心数、系统、内存、固态盘、运行时长、负载、风扇）、CPU / GPU 温度时间图、全宽网络 I/O 与 Wi-Fi 区域（SSID、RSSI 时间图、速率、信道、延迟、丢包）、磁盘读写吞吐，以及每个标签页下方的进程排行。头部药丸可选择导轨仪表显示哪一项指标，选择会跨启动保留。 |
| **暂存 (Shelf)** | `tray.fill` | 访达文件随手拖拽暂存，支持三区拖拽分流（`引用 Link` / `移动 Move` 含一键撤销 / `隔空投送 AirDrop`）、框选多选 (Rubber-band)、批量拖拽出轨、一键 ZIP 打包，以及固定交互式悬浮边车预览 (`👁`)。 |
| **剪贴板 (Clipboard)** | `doc.on.clipboard.fill` | 零内存常驻历史管理器，支持框选多选、批量拖拽、一键 ZIP 打包与 AirDrop、固定交互式悬浮边车预览 (`👁`)、颜色预览、图片快照与模糊快筛。 |
| **便签 (Notes)** | `note.text` | Typora 式即时渲染 Markdown 编辑器，支持可调列宽表格、单标签归档与即时快搜、图片就地粘贴与一键导出 `.md`。 |
| **终端 (Terminal)** | `apple.terminal.fill` | 基于 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 打造的多标签页常驻后台终端，支持一键 `cd` 至当前访达目录、Starship / Nerd Font 与即时字体调节，并内置自然语言命令 (`??`)，用一句话写出你想要的命令。 |
| **音乐 (Music)** | `waveform` | 全局媒体播放控制（Apple Music、Spotify 与系统正在播放媒体），支持自底向上 60/120 FPS ProMotion 音柱与平滑进度条、三频带节奏 DSP、CoreAudio 延迟自动补偿、按需功耗门控，以及实时同步歌词（LRCLIB + 网易云多候选智能打分，内置版本切换、`±0.5s` 时间轴微调、强制重抓与隐藏菜单）。 |
| **日历 (Calendar)** | `calendar` | 当日日程纵览，自动提取会议链接（Zoom、腾讯会议、Google Meet 等）。 |
| **待办 (Todos)** | `checklist` | 系统提醒事项深度整合，支持就地勾选完成。 |
| **脚本 (Scripts)** | `terminal.fill` | 一键执行常用维护脚本与开发者常用自动化指令，并支持一句话生成脚本：描述任务，审阅它写出的 zsh 再保存。 |

> 🔌 **开发你自己的插件**：Purah 内置零依赖 C-ABI 外部插件 SDK（`Examples/PurahExamplePlugin`）与 SPM 源码即时热编译加载（`Dev: Load Package...`），由宿主统一接管导轨条、胶囊卡片、声明式顶栏与声明式设置页。详见 [插件开发指南 (中文)](docs/PLUGIN_DEVELOPMENT_GUIDE.md) 或 [Plugin Development Guide (English)](docs/PLUGIN_DEVELOPMENT_GUIDE_EN.md)。
>
> 🎨 **定制与开发主题**：Purah 内置双轨主题微内核，同时支持正交声明式 `.purahtheme` JSON / 资源包，以及基于零依赖 C-ABI（`PurahExternalThemeSDK.swift`）的程序化 Swift 主题包，并通过 [**Purah-Market**](https://github.com/rheatin/Purah-Market) 分发官方示例与社区主题。详见 [主题开发指南 (中文)](docs/THEME_DEVELOPMENT_GUIDE.md) 或 [Theme Development Guide (English)](docs/THEME_DEVELOPMENT_GUIDE_EN.md)。

---

### ⚡ 终端自然语言命令 (`??` / `???`)

没人记得住所有参数。在你已经打开的终端里用一句话描述任务，Purah 帮你把命令写出来：

```zsh
❯ ?? 找出所有大于 1G 的文件，按大小排序
⚡ Purah 正在思考…
find . -type f -size +1g -exec du -h {} + | sort -rh
```

- **不会自动执行。** 建议只会填进输入行，绝不替你回车 —— 先看清、可修改，再按 Return。
- **`???` 解释上一条命令**，结合它的退出状态和刚刚发生的失败。
- **风险等级由本地判定，绝不采信模型。** 每条建议都会由 `CommandRiskClassifier` 按固定词表判为 `safe` / `caution` / `dangerous`，破坏性命令在你回车之前就以红色警告标出。
- **它会核对本机，而不只是模型。** 如果答案里点名的程序本机并不存在（比如 Apple 在 macOS 14.4 删掉的 `airport`），Purah 会把这一事实送回模型让它重答一次，而不是给你一条注定跑不通的命令。
- **输入 `??` 时两个问号会变成粉色并加下划线**，回车之前就能看出已进入 AI 模式。抽屉底部列出两个命令（`??` 可点击，直接键入这两个字符），右端还会显示当前是哪个 AI 在回答、能不能用：绿点=已验证可用，空心圈=HTTP 接口仅已配置未验证，橙点=不可用。点击即打开 AI 助理设置。
- **与 AI 助理同源。** 供应商、CLI、接口地址与密钥全部复用 AI 助理的设置，不需要第二处配置。
- **仅支持 zsh，且不改动你的 dotfiles。** 终端以托管 `ZDOTDIR` 启动，先 source 你真实的 `.zshenv` / `.zshrc`，再追加别名。关闭该功能只是不再设置这个变量。
- **开关位置**：交互终端插件 → **设置 → 自然语言命令**。

---

### ⚡ 终端跑道：一句话生成脚本

终端跑道 → **添加动作** → 用一句话描述任务（`按月份归档下载文件夹`）→ **✨ 生成**，名称、图标、描述与多行 zsh 脚本会一起填好。

- **不按保存就不存在，也不会被执行。** 草案直接落进添加动作的表单本身，每个字段都还能改 —— 只能预览的草案，等于让人不看就保存。
- **校验的是这台机器，不只是模型。** `zsh -n` 只解析不执行；每个命令词都会按动作真正运行时的 PATH 去核对，所以只装在 Homebrew 里的工具会被判为缺失，而不是凌晨三点才报错；`CommandRiskClassifier` 会判定 `safe` / `caution` / `dangerous`，破坏性脚本在你保存之前就会明说。
- **和 `??` 一样只回退重写一次**：脚本点名了本机不存在的工具、或 zsh 无法解析，就带着这个事实回模型一次。重写也失败时，你依然能看到草案，只是问题被写出来而不是被藏起来。
- **与 AI 助理同源。** 供应商与密钥复用 AI 助理的设置，不存在第二处配置。

---

### ⌨️ 全局快捷键与人机工学交互

Purah 的理念是“非请勿扰”，在无意触发时完全隐形，在使用时绝不丢失。

#### 全局快捷键
- **`⌥⇥` (Option + Tab)**：全局一键 **冻结 / 解冻** 导轨，伴随触感胶囊 HUD（可在设置中自定义快捷键）。全屏演示或沉浸写代码时随时隐匿所有边缘交互。
- **`⌃⌥E` (Control + Option + E)**：全局一键呼出 **1:1 桌面实时导轨塑形器**（可在设置中自定义快捷键）。直接在屏幕边框上实时塑形、拉伸尺寸、堆叠与拖拽调整模块。

#### 防误触与防丢失细节
- **边缘轻触唤出**：光标滑到屏幕 **8pt** 物理边框区域（可配置 4–16pt），抽屉即刻平滑滑出。
- **快速划过防误触**：快速横扫屏幕或跨屏移动时自动压制触发，避免意外误弹。
- **推边即刻破界**：有意贴紧外侧边缘持续推边（默认累计 36px 位移）可瞬间打破门禁 0ms 唤出。
- **离开缓冲 (防误关)**：默认 **280ms** 缓冲（敏捷 180ms / 沉稳 400ms，可自定义 100–600ms），光标离开卡片前往边缘按钮时不会突然收起。
- **捕获走廊 (防丢失)**：卡片外围默认设有 **+50pt** 隐形捕获缓冲带（可配置），大幅甩动光标也不会意外丢失交互状态。

---

### 📦 安装

**需要 macOS 14 (Sonoma) 或更高版本（仅限 Apple Silicon）。** 端侧 AI 功能需要 macOS 26。

**1. Homebrew（推荐）**

```bash
brew trust rheatin/tap   # Homebrew 5+ 首次需先信任第三方 tap
brew install --cask rheatin/tap/purah
```

它会自动 tap [homebrew-tap](https://github.com/rheatin/homebrew-tap) 并安装 Purah，同时清掉 macOS 给下载文件打的隔离标记（见下文说明）。升级用 `brew upgrade --cask purah`，或交给 Purah 自带的更新器。

**2. 安装脚本**

从 [Releases](https://github.com/rheatin/Purah/releases/latest) 下载 DMG，打开后双击 **Install Purah.command**。它会把 Purah 复制到「应用程序」、解除系统给下载文件打的隔离标记，然后启动它。脚本是带注释的明文 bash，你可以先读完再双击——它不会改动应用的任何内容。

**3. 如果你自己把 App 拖进了「应用程序」**

macOS 会拒绝打开未经 Apple 公证的应用。Purah 是 MIT 开源的免费软件，正式版采用**固定自签名证书**签名（证书指纹锁定于 `SigningIdentity.lock`，可在版本更新时保留日历与提醒事项等 TCC 权限），长期不接入 99 美元/年的 Apple Developer ID 与公证，因此 Gatekeeper 找不到可核对的官方发布者。

- **macOS 15 (Sequoia) 及更新版本**：双击 Purah → 打开「系统设置 → 隐私与安全性」→ 滑到底 → 点「仍要打开」。
- **macOS 14 (Sonoma)**：右键（或 Control-点击）Purah → **打开** → **打开**。

右键打开这个老办法在 macOS 15 已经被 Apple 移除了。

**4. 自己编译**

如果不放心别人的二进制，源码就是产出它的同一份代码。由于 `build.sh` 会校验 `SigningIdentity.lock` 中锁定的发布证书，外部贡献者本地编译时需传入 `PURAH_ALLOW_IDENTITY_CHANGE=1`（也可以先运行一次 `./scripts/setup-local-signing.sh` 生成本地自签名证书，避免每次重编重置系统权限）：

```bash
git clone https://github.com/rheatin/Purah.git && cd Purah
# 可选（推荐本地开发）：./scripts/setup-local-signing.sh
PURAH_ALLOW_IDENTITY_CHANGE=1 ./build.sh --configuration release
open build/Purah.app
```

每次发布都会在 DMG 旁边附上 SHA-256，可用 `shasum -a 256` 自行核对。

**国内下载（GitHub 慢或打不开）**

GitHub 的 Release 下载会跳转到 `objects.githubusercontent.com`，国内经常被重置。在 [Releases](https://github.com/rheatin/Purah/releases/latest) 获取最新 DMG 链接后，在前面加上加速前缀即可：

```
https://gh-proxy.com/https://github.com/rheatin/Purah/releases/download/<version>/Purah-<version>-macOS.dmg
https://ghfast.top/https://github.com/rheatin/Purah/releases/download/<version>/Purah-<version>-macOS.dmg
```

把 `<version>` 替换为最新版本号即可（详见 [Releases](https://github.com/rheatin/Purah/releases/latest)）。Purah 自带的更新器也是同一套逻辑：直连失败后会自动按同样的加速源重试，不需要额外设置。加速源是第三方服务，下载后仍可对照 Release 页面公布的 SHA-256 核对文件。

**模型服务跑在自己局域网里？** Purah 第一次访问 `192.168.x.x` 或 `*.local` 这类地址时，macOS 会询问「本地网络」权限，请允许。如果 AI 抽屉提示连不上，请到 **系统设置 → 隐私与安全性 → 本地网络** 里打开 Purah —— 若你从源码以 ad-hoc 方式重新编译，签名会发生变化，重编后这个开关可能需要重新打开。

---

### 🛠 编译与测试

```bash
# 克隆仓库
git clone https://github.com/rheatin/Purah.git
cd Purah

# 运行单元测试
swift test --disable-sandbox

# 生产环境 Release 构建
swift build -c release --disable-sandbox

# 运行二进制
.build/release/Purah
```

#### 发布

`./release.sh --publish` 会完成版本递增、构建、签名与发布。完整流程、Homebrew tap 与签名取舍见 [docs/OWNER_ACTIONS.md](docs/OWNER_ACTIONS.md) —— 这是给维护者看的，不是给安装者看的。

---

### 🙏 致谢与参考

- **[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)** (作者 Miguel de Icaza) — 为 Purah 的边缘 GPU 加速终端模拟提供核心支持。
- **[MacToastKit](https://github.com/daniyalmaster693/MacToastKit)** (作者 daniyalmaster693) — 为 Purah 的极简轻量 macOS HUD Toast 提示体系提供设计灵感与参考。

---

### 📄 开源许可证

本项目基于 [MIT License](LICENSE) 开源协议。

<div align="center">
<sub>Crafted with ergonomic obsession for macOS power users. Inspired by the Purah Pad concept.</sub>
</div>
