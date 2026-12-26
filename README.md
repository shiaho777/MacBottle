<div align="center">

<img src="MacBottle/Assets.xcassets/AppIcon.appiconset/512@2x.png" width="96" alt="MacBottle icon" />

# MacBottle 🍾

### Play Windows games on your Mac. Simply.

**MacBottle is a modern Wine wrapper for Apple Silicon, maintained by its community. Pick a container, drop your Windows game in, hit play — no terminal, no hand-configured Wine prefixes, no guesswork. And when a game needs more than the defaults, a community recipe applies the right environment, winetricks, and registry settings for you.**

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
  <a href="#recipes">Recipes</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#roadmap">Roadmap</a> ·
  <a href="#contributing">Contributing</a>
</p>

---

<!-- Hero screenshot slot: add docs/assets/hero.png and embed it here once captured. -->

## Quick start

Zero to gaming in one sitting:

1. **Download** [`MacBottle.zip`](https://github.com/shiaho777/MacBottle/releases/latest) from the latest release (a `.sha256` checksum ships alongside), unzip, and drag **MacBottle.app** to Applications.
2. **First launch** — the setup assistant checks Rosetta 2 and installs a Wine engine from the signed in-app catalog. No terminal, no manual downloads.
3. **Install your game** — create a bottle, point MacBottle at the game's installer or `.exe`. If a community recipe exists for the title, it applies the right renderer, winetricks, and registry tweaks automatically.
4. **Hit play.** Prewarmed engine, real launch feedback, and a run log if anything misbehaves.

Requirements: Apple Silicon, macOS 14+ ([details](#system-requirements)).

---

## Why MacBottle

Running Windows games on Apple Silicon shouldn't require a command-line tutorial. MacBottle does that work for you, and keeps going where a default setup stops:

- **Actively maintained.** Open source and under continuous development — fixes, new recipes, and support for the latest Apple Silicon and macOS land as they arrive.
- **No terminal required.** There is no need to build wine prefixes by hand or memorize `WINEPREFIX`. MacBottle creates, configures, and launches every bottle from a native macOS window.
- **Free and open source.** Everything MacBottle does is GPL-3.0 and built in public — no license fees, no subscriptions, no locked-in features.
- **Recipes that know each game.** A recipe is one JSON file describing what a single game needs: environment variables, winetricks verbs, registry tweaks, and the right renderer. Community-verified, synced from a shared catalog, and applied automatically — environment on every launch, winetricks/registry once per bottle with a resumable receipt. Most wrappers leave you to guess; a recipe hands MacBottle the answer.
- **Local compatibility decisions.** Explicit choices take priority. Automatic selection checks matching local runs, recipe measurements, the title's recommendation, PE imports and installed engine capabilities. Use Launch options to test an alternative once. Report visual issues from a run's details to exclude that combination from automatic selection.
- **Chinese and English, written together.** The UI, recipes, and documentation are authored in both languages from the first line, not translated in afterward.

---

## Capability overview

A quick scan of what's in the box.

| Area | Highlights |
| --- | --- |
| **Bottle management** | Create, configure, rename, and delete bottles; pins/shortcuts; per-bottle engine binding |
| **Game recipes** | Community JSON recipes (Steam / GOG / generic), bundled catalog + remote sync with ETag cache, diff UI with per-row selection |
| **Rendering** | Auto-selected **D3DMetal** (Apple GPTK), **DXVK** (+ async, HUD), **DXMT** (D3D11 → Metal), **vkd3d-proton** (D3D12 → Vulkan), **MoltenVK** for Vulkan titles, or **WineD3D**; Metal HUD/trace; DXR toggle; per-game DXVK config outside the game directory |
| **Wine engine layer** | Signed engine catalog (MetalSharp Wine 11.17 clean + Wine 11.21 fallback), CrossOver-import support; pluggable `WineEngine` protocol |
| **Launch experience** | Wineserver prewarm, launch-status feedback, per-program run logs, force-stop for frozen runtimes, stale-status reconciliation |
| **Bottle internals** | Winetricks catalog with categorized verbs, environment variables, Windows version & enhanced-sync (msync/esync) selection, AVX toggle |
| **Integration** | CLI companion (`MacBottleCmd`), Finder thumbnail previews for `.exe` files, shader-cache wiping |

---

## What you can build

| Source | What MacBottle does | Good for |
| --- | --- | --- |
| Steam library | Install in the shared Steam bottle and identify the game EXE. Play starts the game through Steam and tracks the selected process. | AAA and indie titles on Apple Silicon |
| GOG / DRM-free installers | Install once into a bottle, launch from the programs list | The games you actually own outright |
| Retail / other installers | Attach a `generic` recipe or configure manually | Origin, Battle.net, random installers |
| Legacy 32-bit titles | `classic32` runtime profile forces the WineD3D path | Old games that never got 64-bit ports |
| Non-game Windows apps | Works the same as games — bottles don't care | Office tools, utilities, old shareware |

---

## Full feature map

MacBottle has more switches than a casual glance suggests. The sections below group them by use case, kept collapsible so the top of the page stays scannable.

<details>
<summary><b>🍾 Bottle management</b></summary>

- **One-click creation** — name a bottle, pick a Windows version, go. No prefix path to type, no config file to edit.
- **Per-bottle settings** — environment variables, Windows version (win10/…), enhanced sync (**msync** default, or esync), AVX toggle, Retina mode, DXR.
- **ARM64 Wine on Apple silicon** — in a standalone EXE's program settings, select the local MetalSharp Wine ARM64 app and a backend. Save a confirmed runtime for this program or restore the previous Wine engine. The saved component fingerprint detects replacements even when the bundle version stays the same. See the [Mullion ICB setup](scripts/benchmarks/README.md#experimental-mullion-icb-bridge) for optional x64 compatibility and buffer reuse modes. This uses a separate Windows prefix. Original saves, registry entries, and Steam installations stay in the original bottle. See [launch and validation notes](docs/RUNTIME_VALIDATION.md#arm64-wine).
- **Mullion v8 (experimental)** — on Apple silicon with macOS 26 or later, [install the local v8 build](scripts/benchmarks/README.md#optional-mullion-v8-engine) and select it under **Wine engine** for a standalone x64 program. Selecting it saves the configuration without starting the program. Use **Restore previous Wine engine** to switch back.
- **Performance selection** — comparable, repeated frame measurements break ties between stable launch options. MacBottle tracks P95, P99 and 1% low alongside crash and startup history. Review the evidence in Launch options. [Measurement and ranking rules](docs/RUNTIME_VALIDATION.md#本机性能优选).
- **Engine binding** — pin a bottle to a specific Wine engine, or leave it on auto-select (`LaunchEnginePolicy` decides per launch).
- **Pins** — pin any installed program to the bottle home screen as a launch shortcut, with its own environment arguments.
- **Winetricks catalog** — categorized verb table with one-click install (vcrun, dotnet, and friends).
- **Housekeeping** — rename, delete, force-stop every running process in a bottle from the menu bar.

</details>

<details>
<summary><b>🧪 Recipe system</b></summary>

- **Bundled catalog** — recipes ship inside the app and load at startup; zero configuration required.
- **Remote sync** — the catalog updates from a GitHub-backed manifest (`_index.json`, regenerated by CI on every merge) with ETag conditional GETs against the raw CDN — effectively unbounded rate limits, no API keys. Every download is verified against a SHA-256 digest from the manifest before it is accepted.
- **Diff UI** — entering the game list checks for changes and shows a sheet with `+ new / − removed / ~ updated`, per-row checkboxes, and a "sync selected" footer. Nothing interrupts you when there are no changes.
- **Game detail sheets & installer** — browse recipes as a library, read compatibility notes, and run a guided install that creates a bottle, applies winetricks/registry, and launches.
- **Recipe wins on conflict** — a recipe is a narrower, community-vetted source of truth than bottle defaults; detach it if you disagree.

</details>

<details>
<summary><b>⚙️ Wine engine layer</b></summary>

- **`WineEngine` protocol** — everything about "which Wine build this install uses" lives behind one interface; a future engine swap is a one-line registry change, not a repo-wide search-and-replace.
- **`CrossOverEngine`** — the first concrete engine, carrying the Whisky/CrossOver-derived packaging forward.
- **Signed manifest catalog** — `engine-manifest.json` is Ed25519-signed and now describes engine packages (display name, capabilities, archive layout). The catalog picks the newest compatible release per engine, prefers native arm64 on ties, and keeps x86_64 visible through Rosetta. Adding an engine is a signed manifest entry, not a new Swift subclass.
- **Manifest-driven installer** — digest-verified download, then the install layout named by the manifest (`wine-root` or `gcenx-app-bundle`). Settings lists every signed package that is not installed yet.
- **`LaunchEnginePolicy`** — per-launch decision engine: scans PE imports + runtime profile, honors bottle pinning and recipe `renderer`, and falls back gracefully when D3DMetal isn't installed.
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

## Recipes

Recipes are the reason this project exists as a distinct fork, and they are MacBottle's primary growth mechanism. A recipe is a single JSON file — no Swift knowledge required to contribute one:

```
MacBottleKit/Sources/MacBottleKit/Recipes/
  steam/<AppID>.json       # e.g. steam/2358720.json for Black Myth: Wukong
  gog/<ProductID>.json     # e.g. gog/1207658930.json for The Witcher 2
  generic/<slug>.json      # out-of-platform titles or retail installers
```

Each recipe declares the game's DirectX version, minimum macOS, recommended renderer, optional winetricks verbs, environment variables, registry tweaks, and an honest compatibility tier (platinum → broken, on the ProtonDB scale). CI validates every file against the real Swift `Recipe` type, so a recipe either decodes or it tells you exactly which field is wrong.

The full schema, examples, and review criteria live in [`docs/RECIPE_AUTHORING.md`](docs/RECIPE_AUTHORING.md).

---

## Architecture

```
MacBottle/                  macOS app target — SwiftUI views, bottle/program UX
MacBottleKit/               Core library (SwiftPM) — models, Wine invocation, recipes
  ├─ Recipe/             Recipe types, loader, applier, remote sync, diff
  ├─ Recipes/            Shipped recipe JSON files
  ├─ WineEngine/         Engine protocol, signed package catalog, installer, launch policy
  ├─ Bottle/             Bottle / Program / settings models
  ├─ Wine/               Launch coordinator, run logs, force-stop, renderers, optimizers
  ├─ NativeBridge/       Native Steam download (steamcmd, depot, VDF)
  ├─ NativeJava/         macOS JDK launcher for launch4j JARs
  └─ PE/                 Windows PE parser (imports, architecture, graphics API)
MacBottleCmd/               CLI companion
MacBottleThumbnail/         Finder thumbnail extension for PE files
```

A game launch merges environments in a strict order — program defaults → bottle settings → recipe overrides (recipe wins) — then spawns `wine <exe>` through the engine selected by `LaunchEnginePolicy`. Side-effectful recipe fields (winetricks, registry) run once per bottle before the first launch, with a resumable on-disk receipt. If no recipe is attached, the path is identical to upstream Whisky; the recipe layer is purely additive.

The complete design rationale lives in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

---

## Roadmap

The plan runs as four parallel tracks — **engine & distribution**, **recipe ecosystem**, **release engineering**, and **platform & branding** — with version numbers as checkpoints:

| Version | Status | Core deliverable |
| -- | -- | -- |
| v0.1 – v0.5 | ✅ Done | Brand switch, runnable app, recipe system, CI + docs + Recipe UI, engine abstraction, remote recipe sync |
| v0.6 | ✅ Done | User-switchable engines; a second engine implementation is evaluated separately on the engine track |
| v0.7 | ✅ Released | Signed, manifest-driven engine distribution; packaging/signing tooling; source rename finished and guarded; first published GitHub Release |
| v1.0 | Goal | Formal release, gated by an explicit definition of done |

The full plan — including the track breakdown and the explicit non-goals (no virtualization, no DRM/anti-cheat workarounds, no game content) — is in [`PROJECT_PLAN.md`](PROJECT_PLAN.md).

---

## System requirements

- **CPU:** Apple Silicon (M1 / M2 / M3 / M4 series)
- **OS:** macOS Sonoma 14.0 or later
- **Recommended:** 16 GB RAM or more, macOS 15 Sequoia or later

MacBottle does not ship game content. You obtain games through legitimate channels (Steam, Epic, GOG, Battle.net); MacBottle only concerns itself with running them well on your Mac.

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
| **Recipes** | Get a game running, then add or update its JSON recipe — the highest-impact contribution there is | hours |
| **Issues** | Report a bug, request a feature, or file a recipe request for a game you can't run | minutes |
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
