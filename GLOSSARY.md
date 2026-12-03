# Purah

Purah is a macOS ambient edge-rail workspace where dockable modules slide smoothly out from physical screen edges and share a unified visual language across drawers, rails, and settings.

## Language

**Rail**:
The thin magnetic strip anchored along a physical screen edge that hosts docked **Pods** and triggers their expansion.
_Avoid_: Dock, sidebar, bar

**Pod**:
A mountable functional module on a **Rail**, consisting of a docked rail bar and an expandable **Drawer**.
_Avoid_: Widget, tool, panel

**Drawer**:
The pop-out surface attached to a **Pod** (in composite, stepped chip, or merged overview form) where the user reads live state or interacts with the module.
_Avoid_: Popover, card, window

**Pod Plugin**:
An executable built-in or external extension that supplies a **Pod**'s behavior, live state, and **Drawer** body.
_Avoid_: Theme plugin, skin, addon

**Theme Pack**:
A versioned visual specification (Track 1 declarative `.purahtheme` JSON or asset bundle, optionally paired with a Track 2 capability-declared C-ABI surface renderer) defining Purah's colors, materials, borders, corners, typography, motion character, and terminal palette across **Rails**, **Drawers**, and Settings.
_Avoid_: Theme plugin, skin, CSS theme

**Appearance Mode**:
The user's global polarity preference (`System`, `Dark`, or `Light`) that determines which **Theme Variant** is active.
_Avoid_: Theme style, dark mode toggle

**Theme Variant**:
One polarity-specific palette and surface specification (`dark` or `light`) inside a **Theme Pack**.
_Avoid_: Sub-theme, color mode

**Pod Accent Policy**:
The rule deciding whether docked **Pods** display distinct per-pod colors (`perPod`) or converge onto a single theme accent (`monochrome`), while keeping semantic alarm states governed by the active **Theme Pack**.
_Avoid_: Pod color mode, monochrome hack

**Market**:
Purah's unified ecosystem gallery in Settings for discovering, importing, switching, and managing both **Pod Plugins** and **Theme Packs**.
_Avoid_: Plugin store, theme store

**Theme Catalog Entry**:
A remote directory listing inside the **Market** catalog (`Purah-Market`'s `catalog.json`) describing a downloadable **Theme Pack**'s identity, preview metadata, source URL (routed through `ReleaseMirror`), and optional `sha256` digest without colliding with built-in theme IDs.
_Avoid_: Theme manifest, catalog plugin
