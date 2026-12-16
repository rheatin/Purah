<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/Purah-icon-macOS-1024.png">
  <img src="assets/Purah-icon-macOS-1024.png" width="128" height="128" alt="Purah App Icon" />
</picture>

# Purah
### macOS Magnetic Edge Rails & Ambient Ergonomic Kernel

[![Swift 6.0](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://apple.com/macos)
[![60 / 120 FPS Waveform](https://img.shields.io/badge/Waveform-60%20%2F%20120%20FPS-147EFB?style=flat-square&logo=apple&logoColor=white)](https://developer.apple.com/documentation/quartzcore)
[![Zero Block Click-Through](https://img.shields.io/badge/Windowing-Zero--Block%20Click--Through-success?style=flat-square)](https://github.com)
[![License MIT](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](LICENSE)

<br />

English &nbsp;|&nbsp; [**简体中文 (Chinese)**](README_CN.md)

</div>

---

<br />

### 💡 What is Purah?

**Purah** is an ultra-lightweight ambient desktop companion for macOS. Sitting silently as non-intrusive ambient strips along the physical borders of your screen, Purah activates when your cursor glides to the display bezel—springing interactive cards inward toward the center with physical, co-planar fluidity.

It runs quietly in the background without stealing focus or cluttering your Dock, guaranteeing **100% click-through pass-through** to underlying apps and code editors.

---

### 🎬 See it in motion

Thirteen real screen recordings — no mockups, no motion graphics. Each clip is the shipping app, captured on a 1470 × 956 display.

<table>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/12-ai-action.gif" width="400" alt="AI Assistant drafting a calendar entry from one sentence" />
      <br />
      <sub><b>AI · One sentence, one entry</b><br />The model proposes; the card shows exactly what Save will write.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/13-ai-polish.gif" width="400" alt="AI polish showing a word-by-word diff" />
      <br />
      <sub><b>AI · Polish with a diff</b><br />Every word it changed is marked, so you keep what you meant.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/02-ai.gif" width="400" alt="Typing ?? in the terminal to write a shell command" />
      <br />
      <sub><b>Terminal · <code>??</code></b><br />Describe the task; Purah writes the command and never runs it.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/03-scripts.gif" width="400" alt="Script Runway drafting a zsh action from one sentence" />
      <br />
      <sub><b>Scripts</b><br />Describe a job in one sentence; review the zsh it drafts.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/01-music.gif" width="400" alt="Music waveform visualizer on the screen edge" />
      <br />
      <sub><b>Music</b><br />A 60 / 120 FPS ProMotion visualizer driven live by system audio & Now Playing.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/11-vitals.gif" width="400" alt="Vitals process inspector" />
      <br />
      <sub><b>Vitals</b><br />CPU, memory, thermal, disk, battery — and who is using the machine.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/04-clipboard.gif" width="400" alt="Clipboard history with formats and search" />
      <br />
      <sub><b>Clipboard</b><br />Color formats, pretty-printed JSON, instant fuzzy search.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/05-notes.gif" width="400" alt="Notes live Markdown editor" />
      <br />
      <sub><b>Notes</b><br />Live Markdown, autosaved as you type.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/06-shelf.gif" width="400" alt="Shelf gathering files into one archive" />
      <br />
      <sub><b>Shelf</b><br />Gather, pack, send — drop two folders in and get one archive.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/08-calendar.gif" width="400" alt="Calendar agenda with one-click meeting join" />
      <br />
      <sub><b>Calendar</b><br />The next meeting, one click away.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/10-sculptor.gif" width="400" alt="Rail Sculptor dragging three pods into one stack" />
      <br />
      <sub><b>Rail Sculptor</b><br />Drag three pods together and they become one stack.</sub>
    </td>
    <td width="50%" align="center" valign="top">
      <img src="assets/demos/07-alerts.gif" width="400" alt="Breathing Beacon alert beside a pod" />
      <br />
      <sub><b>Alerts · Breathing Beacon</b><br />A physical pill that double-flashes beside the pod.</sub>
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center" valign="top">
      <img src="assets/demos/09-toast.gif" width="400" alt="Reminder toast rising from the bottom edge of the screen" />
      <br />
      <sub><b>Reminder Toast</b><br />The moment an event starts, a capsule rises from the screen's bottom edge.</sub>
    </td>
  </tr>
</table>

---

### ✨ Key Features

- **⚡️ Zero-Block Click-Through**: Transparent empty space lets clicks pass straight through to desktop windows, Finder, and IDEs without blocking your workflow.
- **🎛 Physical Bezel Extrusion**: Drawers slide smoothly out from the screen edge towards the center and retract solidly with zero ghosting.
- **🧱 Unified 3-Layer Elastic Rail Engine**: Stack any modules together like folders, enable optional Dynamic Breathing compression on crowded pages, and seamlessly overflow or organize across multi-page rail spaces with edge portals.
- **📐 1:1 Live Desktop Rail Sculptor (`⌃⌥E`)**: Sculpt, resize, stack/unstack, and move modules across edges and pages directly on your live desktop bezel.
- **💾 Configuration Backup & Restore**: Export, import, and factory-reset your entire workspace layout, shortcuts, and plugin preferences as portable JSON files.
- **💻 Edge Interactive Terminal**: Multi-tab persistent shell powered by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) with full VT100/Xterm emulation, 1-click `cd` to active Finder folder, live font scaling, and Starship / Nerd Font glyphs.
- **🌊 60 / 120 FPS ProMotion Audio Visualizer**: Pure Core Animation (`CALayer`) edge rail visualizer driven by a 60–120Hz `CADisplayLink` and 3-band Butterworth Biquad rhythm DSP with automatic CoreAudio output latency compensation and power-gated audio tapping.
- **🎨 Dual-Track Theme Microkernel & Purah Market**: Ships 4 built-in themes (**Liquid Native**, **Sheikah Slate**, **Daylight Paper**, **Tactile Studio**) with O(1) revision-keyed surface tokens, plus live theme discovery from [**Purah-Market**](https://github.com/rheatin/Purah-Market) (featuring **Obsidian Mono** as the official example theme, automatic mirror failover, and SHA-256 verification).
- **🔔 Three Alert Styles**: `Beacon Bar` (a tinted pill flashing beside the pod), `Sonar Wave` (three staggered ripples), and `Subtle Glow` (a slow ambient bloom). Every style is Core Animation on the render server, so an alerting rail costs ~0.01% CPU instead of redrawing a SwiftUI view every frame — and the rail canvas widens while a pod is alerting, so the glow fades out naturally instead of ending on a hard window edge.
- **🖥 Multi-Display Adaptive**: Follows your cursor across displays while suppressing accidental triggers when crossing screen borders.

---

### 🧩 Built-in Plugins (10 Built-in Plugins)

| Plugin | Icon | Description |
| :--- | :---: | :--- |
| **AI** | `sparkles` | Multi-provider AI workbench supporting On-Device Apple Intelligence (`FoundationModels`), Local CLI Agents (`claude`, `pi`, `codex`, custom), and OpenAI / Anthropic / Ollama HTTP APIs. Features frontmost selection capture, 50/50 split drop zones (New Session vs. Follow-up), inline diff polishing, custom role prompts, built-in local file skills, and MCP server integration. A decomposed role chip answers inline; when the answer is longer than the chip, hover it to read the full text in a floating preview instead of losing it to the ellipsis. |
| **Vitals** | `waveform.path.ecg` | Deep Darwin/IOKit telemetry across a unified 2x2 overview grid (CPU User/Sys/LoadAvg/Load, GPU, RAM App/Wired/Compressed/Swap, Battery Health/Cycles), a machine-facts row (chip, cores, OS, RAM, SSD, uptime, load, fan), CPU/GPU temperature history, full-width Network I/O plus a Wi-Fi band (SSID, RSSI history, speed, channel, latency, loss), Disk R/W throughput, and a ranked process list under every tab. The header pill chooses which metric the rail gauge draws, and that choice is remembered across launches. |
| **Shelf** | `tray.fill` | Desktop staging shelf with 3-zone drag-and-drop (`Link` / `Move` with 1-click Undo / `AirDrop`), marquee rubber-band multi-selection, batch drag-out, 1-click ZIP, and pinned interactive floating sidecar preview (`👁`). |
| **Clipboard** | `doc.on.clipboard.fill` | Instant history manager with marquee rubber-band multi-selection, batch drag-out, 1-click ZIP & AirDrop, pinned interactive floating sidecar preview (`👁`), color preview, image caching, and fuzzy search. |
| **Notes** | `note.text` | Typora-style live Markdown & resizable tables, one-tag filing and instant search, image paste, and 1-click `.md` export. |
| **Terminal** | `apple.terminal.fill` | Multi-tab persistent shell powered by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) with 1-click `cd` to active Finder folder, Starship & Nerd Font glyph support, and natural-language commands (`??`) that write the shell command for you. |
| **Music** | `waveform` | Universal playback controller (Apple Music, Spotify, and system Now Playing) with bottom-to-top 60/120 FPS ProMotion VU tower & smooth progress bar, 3-band rhythm DSP with auto CoreAudio latency compensation, power-gated audio tap, and live synced lyrics (LRCLIB + NetEase) with multi-candidate scoring and an in-drawer correction menu (version switcher, `±0.5s` timing offset, re-fetch, hide). |
| **Calendar** | `calendar` | Day agenda timeline with meeting link detection (`Zoom`, `Meet`, `Teams`). |
| **Todos** | `checklist` | System Reminders integration with one-tap completion. |
| **Scripts** | `terminal.fill` | Quick-fire developer automation runway for everyday maintenance tasks, with one-sentence script drafting: describe the job and review the zsh it writes. |

> 🔌 **Build Your Own Plugins**: Purah ships a zero-dependency C-ABI External Plugin SDK (`Examples/PurahExamplePlugin`) and instant SPM JIT loading (`Dev: Load Package...`) with host-owned rail bars, stepped cards, declarative headers, and declarative settings. See the [Plugin Development Guide (English)](docs/PLUGIN_DEVELOPMENT_GUIDE_EN.md) or [插件开发指南 (中文)](docs/PLUGIN_DEVELOPMENT_GUIDE.md).
>
> 🎨 **Build Your Own Themes**: Purah ships a dual-track theme microkernel supporting both orthogonal declarative `.purahtheme` JSON / asset bundles and programmable Swift Theme Packages via a zero-dependency C-ABI (`PurahExternalThemeSDK.swift`), with official theme distribution through [**Purah-Market**](https://github.com/rheatin/Purah-Market). See the [Theme Development Guide (English)](docs/THEME_DEVELOPMENT_GUIDE_EN.md) or [主题开发指南 (中文)](docs/THEME_DEVELOPMENT_GUIDE.md).

---

### ⚡ Natural-Language Commands in the Terminal (`??` / `???`)

Nobody remembers every flag. Describe the task in the terminal you already have open and Purah writes the command:

```zsh
❯ ?? find every file over 1 GB, sorted by size
⚡ Purah is thinking…
find . -type f -size +1g -exec du -h {} + | sort -rh
```

- **Nothing runs on its own.** The suggestion is placed on the input line, never executed — read it, edit it, then press Return.
- **`???` explains the last command**, with its exit status and the failure you just hit.
- **Risk is decided locally, not by the model.** Every suggestion is classified into `safe` / `caution` / `dangerous` from a fixed vocabulary by `CommandRiskClassifier`; anything destructive is printed in red before you can press Return.
- **It checks the machine, not just the model.** If the answer names a binary that is not installed here — `airport`, which Apple deleted in macOS 14.4 — Purah sends that fact back for one corrective turn instead of handing you a command that cannot run.
- **Typing `??` turns it pink and underlined** so the mode is visible *before* Return. The drawer footer names both commands (`??` is clickable there and types the two characters for you) and shows, at its right edge, which AI is answering and whether it is usable — a filled green dot when verified, a hollow one when an HTTP endpoint is merely configured, orange when it cannot answer. Clicking it opens the AI Assistant settings.
- **Same brain as the AI Assistant.** Provider, CLI, endpoint and credentials come from your AI Assistant settings — there is no second place to configure.
- **zsh only, and your dotfiles stay untouched.** The shell is launched with a managed `ZDOTDIR` that sources your real `.zshenv` / `.zshrc` first and adds the alias after it. Turning the feature off simply stops setting the variable.
- **Toggle**: Terminal plugin → **Settings → Natural-Language Commands**.

---

### ⚡ Script Runway: Describe a Job, Get a Script

Scripts → **Add Action** → describe the job in one sentence (`archive downloads by month`) → **✨ Generate** fills in the name, icon, description and a multi-line zsh script.

- **Nothing is saved or run until you press Save.** The draft lands in the add-action form itself, where every field is still editable — a draft you can only preview is a draft you save unread.
- **The machine checks it, not just the model.** `zsh -n` parses the script without running it; every command word is resolved against the PATH the action will actually run under, so a Homebrew-only tool is reported as missing rather than failing at 3 a.m.; `CommandRiskClassifier` labels the script `safe` / `caution` / `dangerous`, and a destructive one says so before you keep it.
- **One corrective turn**, exactly like `??`: a script naming a tool this Mac does not have — or one zsh cannot parse — goes back to the model once. If the retry fails too, you still see the draft, with the problem stated instead of hidden.
- **Same brain as the AI Assistant.** Provider and credentials come from the AI Assistant settings; there is no second place to configure.

---

### ⌨️ Global Shortcuts & Ergonomic Interactions

Purah is designed to stay completely out of your way until intentionally summoned.

#### Global Shortcuts
- **`⌥⇥` (Option + Tab)**: Global **Freeze / Unfreeze** rails toggle with a tactile HUD (customizable in Settings). Use it anytime during full-screen presentations or focused coding sessions.
- **`⌃⌥E` (Control + Option + E)**: Global **1:1 Live Desktop Rail Sculptor** toggle (customizable in Settings). Sculpt, resize, stack/unstack, and move modules directly on your live desktop bezel.

#### Anti-Accidental Touch & Anti-Loss Details
- **Edge Summon**: Slide your cursor to the **8pt** physical screen bezel (configurable 4–16pt) to pop out the corresponding drawer.
- **Swipe Rejection**: Rapid flings across screen edges or moving between displays are ignored to prevent accidental popups.
- **Resistance Breakthrough**: Pushing deliberately against the outer bezel (36px of accumulated motion by default) immediately opens the drawer with 0ms delay.
- **Exit Grace Window**: A **280ms** buffer (balanced default; 180ms agile / 400ms deliberate, configurable 100–600ms) prevents drawers from collapsing if your cursor momentarily slips off while reaching for corner buttons.
- **Catch Corridor**: An invisible **+50pt** catch buffer (configurable) extends past the card edge, ensuring drawers stay open even during fast cursor movements.

---

### 📦 Install

**Requires macOS 14 (Sonoma) or later on Apple Silicon.** The on-device AI features need macOS 26.

**1. Homebrew (recommended)**

```bash
brew trust rheatin/tap   # Homebrew 5+: trust the third-party tap once
brew install --cask rheatin/tap/purah
```

That taps [homebrew-tap](https://github.com/rheatin/homebrew-tap) and installs Purah, cleaning up the quarantine flag macOS attaches to downloads on the way (see the note below). Upgrade with `brew upgrade --cask purah`, or let Purah's own updater do it.

**2. The installer**

Download the DMG from [Releases](https://github.com/rheatin/Purah/releases/latest), open it, and double-click **Install Purah.command**. It copies Purah into Applications, clears the download flag macOS attaches to anything fetched from the internet, and launches it. The script is plain, commented bash — read it first if you like; it changes nothing inside the app.

**3. If you moved the app into Applications yourself**

macOS refuses to open apps that are not notarized by Apple. Purah is free and MIT-licensed, and shipped releases are signed with a **pinned self-signed certificate** (`SigningIdentity.lock`, so macOS preserves your Calendar/Reminders permissions across updates) rather than a paid $99/year Apple Developer ID, so Gatekeeper has no notarized publisher to check.

- **macOS 15 (Sequoia) and later** — double-click Purah, then open **System Settings → Privacy & Security**, scroll to the bottom, and click **Open Anyway**.
- **macOS 14 (Sonoma)** — right-click (or Control-click) Purah → **Open** → **Open**.

The right-click trick no longer exists on macOS 15 and later; Apple removed that menu item.

**4. Build it yourself**

If you would rather not trust a binary, the source is the same code that produced it. Because `build.sh` verifies the release certificate pinned in `SigningIdentity.lock`, external contributors should pass `PURAH_ALLOW_IDENTITY_CHANGE=1` (and optionally run `./scripts/setup-local-signing.sh` once to create a local self-signed certificate so macOS preserves permissions across your own rebuilds):

```bash
git clone https://github.com/rheatin/Purah.git && cd Purah
# Optional (recommended for local dev): ./scripts/setup-local-signing.sh
PURAH_ALLOW_IDENTITY_CHANGE=1 ./build.sh --configuration release
open build/Purah.app
```

Every release publishes its SHA-256 beside the DMG; check it with `shasum -a 256`.

**Downloading from mainland China**

GitHub release downloads redirect to `objects.githubusercontent.com`, which is frequently reset there. Grab the DMG URL from [Releases](https://github.com/rheatin/Purah/releases/latest) and prefix it with an acceleration proxy:

```
https://gh-proxy.com/https://github.com/rheatin/Purah/releases/download/<version>/Purah-<version>-macOS.dmg
https://ghfast.top/https://github.com/rheatin/Purah/releases/download/<version>/Purah-<version>-macOS.dmg
```

Replace `<version>` with the release tag (for example from [Releases](https://github.com/rheatin/Purah/releases/latest)). Purah's updater already does the same thing on its own: it retries through these prefixes when the direct download fails, with no setting to flip. The proxies are third-party, so compare the file against the SHA-256 published on the release page.

**Using a model server on your own network?** The first time Purah reaches an address like `192.168.x.x` or `*.local`, macOS asks for Local Network access — allow it. If the AI drawer reports that it cannot connect, check **System Settings → Privacy & Security → Local Network** and turn Purah on there; if you rebuild from source with an ad-hoc signature, the app's signature changes and the switch may need to be re-enabled.

---

### 🛠 Building & Verification

```bash
# Clone the repository
git clone https://github.com/rheatin/Purah.git
cd Purah

# Run test suite
swift test --disable-sandbox

# Build release binary
swift build -c release --disable-sandbox

# Launch the app
.build/release/Purah
```

#### Releasing

`./release.sh --publish` bumps, builds, signs and publishes. The runbook, the
Homebrew tap and the signing trade-offs are in
[docs/OWNER_ACTIONS.md](docs/OWNER_ACTIONS.md) — notes for whoever ships Purah,
not for people installing it.

---

### 🙏 Acknowledgments

- **[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)** by Miguel de Icaza — powering Purah's GPU-accelerated edge terminal emulation.
- **[MacToastKit](https://github.com/daniyalmaster693/MacToastKit)** by daniyalmaster693 — inspiration and implementation reference for minimal, non-intrusive macOS HUD toasts.

---

### 📄 License

Project Purah is licensed under the [MIT License](LICENSE).

<div align="center">
<sub>Crafted with ergonomic obsession for macOS power users. Inspired by the Purah Pad concept.</sub>
</div>
