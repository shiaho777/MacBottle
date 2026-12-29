<div align="center">

<img src="MacBottle/Assets.xcassets/AppIcon.appiconset/512@2x.png" width="96" alt="MacBottle icon" />

# MacBottle 🍾

### Play Windows games on your Mac. Simply.

**MacBottle runs Windows games on Apple Silicon with Wine. Add your own game folder or ZIP, or pick a public download from the built-in catalog. Your library lives on your Mac. No MacBottle account or game store is required.**

**English** · [简体中文](.github/docs/README_CN.md)

[![Release](https://img.shields.io/github/v/release/shiaho777/MacBottle?style=for-the-badge&color=brightgreen)](https://github.com/shiaho777/MacBottle/releases/latest)
[![Build](https://img.shields.io/github/actions/workflow/status/shiaho777/MacBottle/Build.yml?style=for-the-badge&label=CI)](https://github.com/shiaho777/MacBottle/actions/workflows/Build.yml)
[![License](https://img.shields.io/badge/License-GPL--3.0-blue?style=for-the-badge)](LICENSE)
[![Platform](https://img.shields.io/badge/macOS-14%2B-black?style=for-the-badge&logo=apple&logoColor=white)](#system-requirements)
[![Chip](https://img.shields.io/badge/Apple%20Silicon-Only-red?style=for-the-badge)](#system-requirements)
[![Swift](https://img.shields.io/badge/Swift-6-orange?style=for-the-badge&logo=swift&logoColor=white)](#)

</div>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#why-macbottle">Why MacBottle</a> ·
  <a href="#capability-overview">Capability overview</a> ·
  <a href="#what-you-can-build">What you can build</a> ·
  <a href="#full-feature-map">Feature map</a> ·
  <a href="#game-catalog">Game catalog</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#roadmap">Roadmap</a> ·
  <a href="#contributing">Contributing</a>
</p>

---

<!-- Hero screenshot slot: add docs/assets/hero.png and embed it here once captured. -->

## Quick start

1. Install MacBottle and complete the Wine setup. The setup assistant checks Rosetta when the selected engine needs it.
2. Choose **Add Game** in **Discover Games** or **My Games**, or press **⌘O**. Select a folder containing a Windows EXE, a ZIP, or the EXE itself. If several programs appear, select the game you want to start.
3. Choose **Add to Library** or **Add & Play**. MacBottle remembers your selection in **My Games**.

To try a game from **Discover Games**, select its card, check the project and download host, then choose **Download Only** or **Download & Play**. The new library is in this source tree. [Released builds](https://github.com/shiaho777/MacBottle/releases/latest) may have the older interface.

Requirements: Apple Silicon, macOS 14+ ([details](#system-requirements)).

---

## Why MacBottle

Running Windows games on Apple Silicon shouldn't require a command-line tutorial. MacBottle does that work for you, and keeps going where a default setup stops:

- **Local library.** Games open from their saved executable. The app remembers your choice of launch file and Wine bottle across restarts.
- **Offline play.** Install the engine, any required dependencies and the game while online. Games that support offline play can then launch without contacting the catalog. Games with their own online checks still need them.
- **Automatic setup.** MacBottle inspects the executable and installed engines and uses matching local run history. Explicit choices take priority.
- **Open catalog.** A static file in this repository lists public downloads. You can add your own games without listing them publicly.
- **Free and open source.** MacBottle is licensed under GPL-3.0.

---

## Capability overview

A quick scan of what's in the box.

| Area | Highlights |
| --- | --- |
| **Bottle management** | Create, configure, rename, and delete bottles; pins/shortcuts; per-bottle engine binding |
| **Games** | Local folders, EXEs, ZIP imports and verified downloads from the publisher. A bundled catalog and optional GitHub refresh keep browsing available offline. |
| **Rendering** | Auto-selected **D3DMetal** (Apple GPTK), **DXVK** (+ async, HUD), **DXMT** (D3D11 → Metal), **vkd3d-proton** (D3D12 → Vulkan), **MoltenVK** for Vulkan titles, or **WineD3D**; Metal HUD/trace; DXR toggle; per-game DXVK config outside the game directory |
| **Wine engine layer** | Signed engine catalog (MetalSharp Wine 11.17 clean + Wine 11.21 fallback), CrossOver-import support; pluggable `WineEngine` protocol |
| **Launch experience** | Wineserver prewarm, launch-status feedback, per-program run logs, force-stop for frozen runtimes, stale-status reconciliation |
| **Bottle internals** | Winetricks catalog with categorized verbs, environment variables, Windows version & enhanced-sync (msync/esync) selection, AVX toggle |
| **Integration** | CLI companion (`MacBottleCmd`), Finder thumbnail previews for `.exe` files, shader-cache wiping |

---

## What you can build

| Source | What MacBottle does | Good for |
| --- | --- | --- |
| Game folder or EXE | Use files in place. Keep the folder and its contents together. | Portable games |
| Local ZIP | Extract into Application Support. The original ZIP can be removed after import. | Archived games |
| Discover Games | Check the size, SHA-256 and expected EXE before adding the game. | Public standalone games |
| Installer | Run the installer and select the installed EXE if needed. | Other Windows software |
| Legacy 32-bit titles | `classic32` runtime profile forces the WineD3D path | Old games that never got 64-bit ports |
| Non-game Windows apps | Works the same as games — bottles don't care | Office tools, utilities, old shareware |

---

## Full feature map

MacBottle has more switches than a casual glance suggests. The sections below group them by use case, kept collapsible so the top of the page stays scannable.

<details>
<summary><b>🍾 Bottle management</b></summary>

- **One-click creation** — name a bottle, pick a Windows version, go. No prefix path to type, no config file to edit.
- **Per-bottle settings** — environment variables, Windows version (win10/…), enhanced sync (**msync** default, or esync), AVX toggle, Retina mode, DXR.
- **ARM64 Wine on Apple silicon** — in a standalone EXE's program settings, select the local MetalSharp Wine ARM64 app and a backend. Save a confirmed runtime for this program or restore the previous Wine engine. The saved component fingerprint detects replacements even when the bundle version stays the same. See the [Mullion ICB setup](scripts/benchmarks/README.md#experimental-mullion-icb-bridge) for optional x64 compatibility and buffer reuse modes. This uses a separate Windows prefix. Original saves, registry entries and installed games stay in the original bottle. See [launch and validation notes](docs/RUNTIME_VALIDATION.md#arm64-wine).
- **Mullion v8 (experimental)** — on Apple silicon with macOS 26 or later, [install the local v8 build](scripts/benchmarks/README.md#optional-mullion-v8-engine) and select it under **Wine engine** for a standalone x64 program. Selecting it saves the configuration without starting the program. Use **Restore previous Wine engine** to switch back.
- **Performance selection** — comparable, repeated frame measurements break ties between stable launch options. MacBottle tracks P95, P99 and 1% low alongside crash and startup history. Review the evidence in Launch options. [Measurement and ranking rules](docs/RUNTIME_VALIDATION.md#本机性能优选).
- **Engine binding** — pin a bottle to a specific Wine engine, or leave it on auto-select (`LaunchEnginePolicy` decides per launch).
- **Pins** — pin any installed program to the bottle home screen as a launch shortcut, with its own environment arguments.
- **Winetricks catalog** — categorized verb table with one-click install (vcrun, dotnet, and friends).
- **Housekeeping** — rename, delete, force-stop every running process in a bottle from the menu bar.

</details>

<details>
<summary><b>🎮 Games</b></summary>

- Drag a ZIP or game folder into the main window, or open a ZIP with MacBottle in Finder.
- **My Games** remembers your choice of covers or list view. Games are sorted by last launch by default. Sort by date added or name, or star games and select **Favorites**.
- Right-click a game to rename its library entry, change launch options, or show its files. If you move a folder, choose **Change Launch File** and select the new EXE. Saving keeps the bottle and does not launch the program.
- Removing a listing keeps the game, bottle and saves on disk.
- Refreshing the catalog updates listings and their cover images. It never replaces a local game or downloads an executable in the background.

</details>

<details>
<summary><b>⚙️ Wine engine layer</b></summary>

- **`WineEngine` protocol** — everything about "which Wine build this install uses" lives behind one interface; a future engine swap is a one-line registry change, not a repo-wide search-and-replace.
- **`CrossOverEngine`** — the first concrete engine, carrying the Whisky/CrossOver-derived packaging forward.
- **Signed manifest catalog** — `engine-manifest.json` is Ed25519-signed and now describes engine packages (display name, capabilities, archive layout). The catalog picks the newest compatible release per engine, prefers native arm64 on ties, and keeps x86_64 visible through Rosetta. Adding an engine is a signed manifest entry, not a new Swift subclass.
- **Manifest-driven installer** — digest-verified download, then the install layout named by the manifest (`wine-root` or `gcenx-app-bundle`). Settings lists every signed package that is not installed yet.
- **`LaunchEnginePolicy`** — per-launch decision engine: scans PE imports + runtime profile, honors explicit engine choices, and falls back gracefully when D3DMetal isn't installed.
- **Temporary engine switching** — auto-select swaps engines for the launch only; your saved selection is restored afterwards.

</details>

<details>
<summary><b>🚀 Launch experience</b></summary>

- **Wineserver prewarm** — the engine is warmed before the game launches, so first clicks aren't dead air.
- **Launch status feedback** — the UI reflects real state instead of silently sitting on a spinner.
- **Run logs** — every program run writes a log you can open from the UI (`⌘L` opens the logs folder); old logs are cleaned up automatically after 7 days.
- **Force-stop** — host-side force stop for frozen Wine runtimes, with `⌘⇧K` to kill all bottles; stale "running" status is reconciled when the game process actually dies.

</details>

<details>
<summary><b>🔌 Integration & tooling</b></summary>

- **CLI companion** — `MacBottleCmd` exposes bottle and launch workflows from the terminal, installed from the app menu.
- **Finder thumbnails** — a Quick Look–style extension renders previews for Windows executables in Finder.
- **Shader-cache management** — one menu item kills bottles and wipes D3DMetal shader caches when graphics misbehave.
- **Setup flow** — first-run assistant for Rosetta 2 and the Wine engine download/install, so a brand-new Mac goes from zero to gaming in one sitting.

</details>

---

## Game catalog

[The catalog](MacBottleKit/Sources/MacBottleKit/Games/catalog.json) and [game covers](docs/GAME_COVERS.md) ship with the app and are available offline. **Refresh Catalog** fetches a newer revision from this repository on GitHub. Game ZIPs come directly from the listed upstream projects. MacBottle needs no application server, catalog account or hosted game storage.

Filter **Discover Games** by genre or choose **Smallest First** for a quick download. Search by name, alias or keywords such as “space trading” or “DCSS”.

| Genre | Games and publisher releases |
| --- | --- |
| Action | [SuperTux](https://github.com/SuperTux/supertux/releases/tag/v0.7.0.1), [C-Dogs SDL](https://github.com/cxong/cdogs-sdl/releases/tag/2.5.0) |
| Adventure | [Dungeon Crawl Stone Soup](https://github.com/crawl/crawl/releases/tag/0.35.0), [Cataclysm: Dark Days Ahead](https://github.com/CleverRaven/Cataclysm-DDA/releases/tag/0.I-1), [Brogue Community Edition](https://github.com/BrogueCE/BrogueCE/releases/tag/v1.16) |
| Puzzle | [Enigma](https://github.com/Enigma-Game/Enigma/releases/tag/1.30), [AAAAXY](https://github.com/divVerent/aaaaxy/releases/tag/v1.8.34) |
| Strategy | [Unciv](https://github.com/yairm210/Unciv/releases/tag/5.0.11), [OpenHV](https://github.com/OpenHV/OpenHV/releases/tag/20250725) |
| Simulation | [The Powder Toy](https://powdertoy.co.uk/Download/Build.html?ID=400), [Endless Sky](https://github.com/endless-sky/endless-sky/releases/tag/v0.11.4) |
| Racing | [SuperTuxKart](https://github.com/supertuxkart/stk-code/releases/tag/1.5) |

The links go to the project releases. The catalog checks cover the Windows ZIP, its checksum and the launch file. In-game behavior and offline play depend on the Mac, engine and game version.

To suggest another game, see [Maintaining the game catalog](docs/GAME_CATALOG.md).

---

## Architecture

```
MacBottle/                  macOS app target — SwiftUI views, bottle/program UX
MacBottleKit/               Core library (SwiftPM) — models, Wine invocation, game library
  ├─ Games/              Catalog, downloads, ZIP extraction and local library
  ├─ Recipe/             Compatibility for previously saved game settings
  ├─ WineEngine/         Engine protocol, signed package catalog, installer, launch policy
  ├─ Bottle/             Bottle / Program / settings models
  ├─ Wine/               Launch coordinator, run logs, force-stop, renderers, optimizers
  ├─ NativeBridge/       Executable discovery and installer staging
  ├─ NativeJava/         macOS JDK launcher for launch4j JARs
  └─ PE/                 Windows PE parser (imports, architecture, graphics API)
MacBottleCmd/               CLI companion
MacBottleThumbnail/         Finder thumbnail extension for PE files
```

Local and downloaded games use the same launch path. MacBottle opens the selected EXE through Wine and keeps its launch settings in the selected bottle. Existing installations can still use their saved settings.

The complete design rationale lives in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

---

## Roadmap

The plan runs as four parallel tracks — **engine & distribution**, **game catalog**, **release engineering**, and **platform & branding** — with version numbers as checkpoints:

| Version | Status | Core deliverable |
| -- | -- | -- |
| v0.1 – v0.5 | ✅ Done | Brand switch, runnable app, game settings, CI, docs and engine abstraction |
| v0.6 | ✅ Done | User-switchable engines; a second engine implementation is evaluated separately on the engine track |
| v0.7 | ✅ Released | Signed, manifest-driven engine distribution; packaging/signing tooling; source rename finished and guarded; first published GitHub Release |
| v1.0 | Goal | Formal release, gated by an explicit definition of done |

The full plan — including the track breakdown and the explicit non-goals (no virtualization, no DRM/anti-cheat workarounds, no game content) — is in [`PROJECT_PLAN.md`](PROJECT_PLAN.md).

---

## System requirements

- **CPU:** Apple Silicon (M1 / M2 / M3 / M4 series)
- **OS:** macOS Sonoma 14.0 or later
- **Recommended:** 16 GB RAM or more, macOS 15 Sequoia or later

The repository contains the game listings and covers. The game files remain with their publishers or on your Mac.

> **Engine availability (2026-11):** the archived upstream feed
> (`data.getwhisky.app`) now returns 404, so MacBottle ships its own
> signed engine catalog: **MetalSharp Wine 11.17 (clean, x86_64/Rosetta)**
> — with DXVK, vkd3d-proton, and MoltenVK built in — plus a
> **Wine 11.21 (Gcenx)** fallback, both installable from the setup
> assistant or Settings. D3DMetal is never redistributed; it is detected
> from a local Game Porting Toolkit install when present. You can also
> reuse an existing Whisky/CrossOver install via **Setup → Import Wine
> engine**, or build a native ARM64 engine with
> [`scripts/build-wine-arm64.sh`](scripts/build-wine-arm64.sh).

---

## Contributing

| Lane | What you do | Effort |
| --- | --- | --- |
| **Games** | Add a public Windows ZIP source and its offline test results to the catalog | hours |
| **Issues** | Report a bug, broken download or missing game | minutes |
| **Code** | Fix a bug or build a feature in the Swift app / MacBottleKit | days |
| **Translation** | Help keep UI copy and docs bilingual (中文 / English) | varies |

All work follows one delivery loop — **Issue → PR → main → CI → merge** (issues close on merge via `Fixes #N` only). The full guide, including the required CI checks and code style, is in [`CONTRIBUTING.md`](CONTRIBUTING.md).

---

## Whisky heritage & credits

MacBottle is a derivative of [Whisky](https://github.com/Whisky-App/Whisky) (created by Isaac Marovitz, GPL-3.0, archived 2025-05-11), and stands on the shoulders of the projects that made Wine-on-Mac possible: CrossOver/WineHQ, Apple's D3DMetal (Game Porting Toolkit), DXVK-macOS, MoltenVK, wine-msync, Sparkle, and more. All original authorship and attribution are preserved in every inherited file and in [`NOTICE`](NOTICE).

## License

[GPL-3.0](LICENSE), consistent with upstream Whisky.

Note: Apple's D3DMetal is a closed-source component with its own license terms. MacBottle does not redistribute D3DMetal itself.

<div align="center">

**Open source · Built for Apple Silicon · Play more, configure less**

</div>
