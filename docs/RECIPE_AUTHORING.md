# Legacy launch settings

This document describes the historical format used by saved programs. To add a downloadable game, follow [the game catalog guide](GAME_CATALOG.md). Existing launch profiles remain separate from the public game catalog.

## Why recipes exist

Default Wine settings are a compromise that runs *most* games acceptably.
Individual games are not most games — they need a specific renderer, a
winetricks verb, an environment variable, or a registry tweak before they
behave. A recipe captures exactly that delta, in a format any player can
read and any developer can review. Attach a recipe to a bottle, and the
launch pipeline (program defaults → bottle settings → **recipe overrides**)
applies it automatically.

## Quick start

1. Install the game and get it running in MacBottle on your Apple Silicon Mac.
2. Note every setting you changed from the defaults: environment variables,
   winetricks verbs, registry tweaks, renderer choice.
3. Copy the closest existing recipe in the same platform folder and edit it.
4. Open a PR. CI will validate your file against the schema below.

## File location

```
MacBottleKit/Sources/MacBottleKit/Recipes/
  steam/<AppID>.json         # e.g. steam/2358720.json for Black Myth: Wukong
  gog/<ProductID>.json       # e.g. gog/1207658930.json for The Witcher 2
  generic/<slug>.json        # out-of-platform titles or retail installers
```

The filename stem should match the numeric id of the recipe's `id` field, so
reviewers can find a file by platform id without grep.

## Recipe schema

| Field | Type | Required | Notes |
| --- | --- | --- | --- |
| `schema` | integer | yes | Use 1 for legacy recipes or 2 for runtime profiles. |
| `id` | string | yes | `<platform>.<platformID>`. Pattern: `^(steam\|gog\|generic)\.[A-Za-z0-9_-]+$`. |
| `title` | string | yes | 1-200 chars, human readable. |
| `icon_url` | string | no | HTTPS URL to a cover image (JPEG/PNG). Steam header art is `https://cdn.cloudflare.steamstatic.com/steam/apps/<AppID>/header.jpg`. ~460×215 or square, under 200 KB recommended. |
| `dx_version` | enum | yes | `d3d9` \| `d3d10` \| `d3d11` \| `d3d12` \| `vulkan` \| `opengl`. |
| `min_macos` | string | yes | Semantic version, e.g. `14.0`. |
| `renderer` | enum | yes | `d3dmetal` (D3D11/12 on Apple Silicon) \| `dxvk` (D3D9/10/11 → Vulkan → MoltenVK) \| `wined3d` \| `moltenvk` (the game's own Vulkan renderer → MoltenVK; DXVK is not in the path) \| `dxmt` (D3D11 → Metal directly, optional DXMT payload) \| `vkd3d` (D3D12 → Vulkan via vkd3d-proton, optional VKD3D payload). |
| `installer` | enum | no | How the game's content is obtained, driving the install UI: `steam` \| `gog` \| `custom`. Omit for configuration-only recipes. The Steam installer requires a canonical positive decimal AppID such as `steam.220`, without leading zeros or suffixes. |
| `main_exe` | string | no | Relative path inside `drive_c` to the main executable after install, e.g. `Program Files/Game/game.exe`. The picker prefers the installation directory in the Steam manifest when available. For Steam, select the game executable. Absolute paths, parent traversal and the Steam client itself are invalid. |
| `winetricks` | string[] | no | Verbs to install, lowercase. Example: `["vcrun2022", "dotnet48"]`. |
| `env` | object | no | String-to-string map. Keys are env vars. Example: `{"WINEESYNC": "1"}`. |
| `registry` | object[] | no | See below. |
| `compatibility` | enum | yes | `platinum` \| `gold` \| `silver` \| `bronze` \| `broken`. |
| `notes` | string | no | Up to 2000 chars, Markdown allowed, shown to users. |

### Runtime profiles

Schema 2 keeps the base renderer and graphics API as defaults. See
[the two Baldur's Gate 3 entry points](../MacBottleKit/Sources/MacBottleKit/Recipes/steam/1086940.json)
and [the Witcher 3 directory-specific profiles](../MacBottleKit/Sources/MacBottleKit/Recipes/steam/292030.json).

Each object in `variants` needs a unique `id`, `executable`, `api`, `renderer` and
`source`. The executable is a case-insensitive path suffix starting on a path
component boundary. Use a relative path with forward slashes to distinguish
two binaries with the same filename. Optional selectors are `architecture`,
`gameVersion`, `engineID` and `translator`. The translator values include
`Rosetta 2`, `FEX`, `native` and `CrossArchitecture`. Missing version or
architecture evidence disqualifies a rule that requires it.

- `curated` entries can affect launch. Explicit API arguments take precedence
  on matching entries, followed by an unambiguous PE import and a unique
  curated API. The planner checks installed engines and compatible backends.
  An explicit engine or replay remains pinned. Matching local history and
  measured combinations precede recipe preferences.
- `fallback` is an ordered list of alternate renderers for the same API. The
  planner considers these when choosing a launch, including after a recorded
  failure. It never restarts a failed game on its own.
- `candidate` requires a `reference` and stays out of automatic selection.
  An eligible standalone program can try a compatible MetalSharp candidate
  explicitly. MetalSharp's `dxmt` option selects Mullion. Preserve the
  distinction between that option and independent DXMT.
- Use `issues` for profile-specific limitations. Map declared Winetricks verbs
  to their purpose using `dependency_reasons`. The same installation plan is
  shared by profiles in one store recipe.

For schema 2, each `measurements` record also needs `executable`, `translator`,
`api`, `engineID` and a frame `source` of `program` or `display`. Include
`averageFPS` and `p99Milliseconds` only when measured. Benchmark executables
belong to their own recipe. Profile IDs appear in the run details.

### Cross-store identities

The library accepts a dropped EXE or a file selected with Identify game.
The local resolver reads Steam manifests, GOG metadata and Epic installation
metadata. A store match can suggest a direct attachment in program settings.
A filename match requires confirmation. Another store edition is displayed
for reference and retains its own installation plan and performance history.

The bundled product links are derived from the
[UMU catalog](https://github.com/Open-Wine-Components/umu-database/blob/9f810cae33135004aca597e87e0a91415feaef5e/umu-database.csv).
To prepare a refresh, use a local CSV and new output files.

```sh
python3 scripts/import-umu.py "$csv" candidates.json
python3 scripts/import-umu.py "$csv" links.json --linked
```

Review the proposed records separately. Drafts deliberately leave macOS
compatibility fields empty. Only reviewed product links belong in
`MacBottleKit/Sources/MacBottleKit/Identities/umu.json`. Keep executable
hints in `executables.json`. Neither file can run installation commands.

### Recovery before installation

In bottle settings, create a named restore point while the bottle is stopped.
Automatic points cover explicit engine changes, manual Winetricks commands
and pending recipe provisioning in existing bottles. The latest six automatic
points are retained. Manual and pre-restore copies are kept until deleted.

A restore replaces metadata, per-path program settings, the captured Wine
registry hives and provisioning receipts. Registry-backed game settings also
roll back. Game directories, external links, Wine binaries and files copied
by installers are outside the snapshot. After an interrupted install, check
the dependency status before retrying. Restoring creates a safety copy first.

### `registry` object shape

```json
{
  "path": "HKCU\\Software\\Wine\\Direct3D",
  "key": "csmt",
  "type": "REG_SZ",
  "value": "enabled"
}
```

- `path` must start with `HKCU\\`, `HKLM\\`, `HKCR\\`, `HKU\\`, or `HKCC\\`.
- `type` is one of `REG_SZ`, `REG_DWORD`, `REG_BINARY`.

`winetricks` verbs and `registry` entries are applied once per
bottle-recipe pairing, with an on-disk receipt so a failed run resumes
instead of repeating expensive verbs. `env` is merged on every launch and
wins over bottle defaults.

### Renderer compatibility

CI rejects contradictory combinations:

| `dx_version` | Allowed `renderer` |
| --- | --- |
| `d3d12` | `d3dmetal`, `vkd3d` |
| `d3d11` | `d3dmetal`, `dxmt`, `dxvk`, `wined3d` |
| `d3d10` | `dxvk`, `wined3d` |
| `d3d9`, `opengl` | `dxvk`, `wined3d` |
| `vulkan` | `moltenvk` |

macOS has no Apple-supplied Vulkan driver; `moltenvk` means
`winevulkan` → MoltenVK → Metal. DXVK is a D3D translator and is never
inserted into a Vulkan title's path. `dxmt` and `vkd3d` are optional
payloads dropped into the engine's `DXMT/` and `VKD3D/` folders. A recipe
that selects them is still schema-valid, but the launch pipeline only
activates the payload when the selected engine actually ships it;
otherwise it falls back to the engine's default renderer.

### Compatibility tiers

Mirrors the ProtonDB scale; choose honestly. If in doubt, go one tier lower.

| Tier | Meaning |
| --- | --- |
| `platinum` | Runs perfectly out of the box. |
| `gold` | Runs perfectly with minor tweaks (some env vars or winetricks). |
| `silver` | Playable with noticeable issues (stutter, occasional crashes). |
| `bronze` | Runs but with significant issues (major bugs, instability). |
| `broken` | Does not run or crashes on launch. |

## Optional measured configurations

The optional `measurements` array describes tested combinations for this recipe. Each entry needs the exact `gameVersion`, `chip` and `system` strings from the runtime snapshot, the engine's full `buildID` as `engineBuild`, and a `renderer` compatible with the recipe's graphics API. For Steam use the build identifier recorded by MacBottle, including the `Steam ` prefix. Only include actual tests with a documented source in the recipe notes. Omit the array if any identifier is unknown.

The planner requires an exact match and an installed, compatible engine. A recipe's compatibility tier alone does not count as a measurement. Matching local runs take priority. A separate MetalSharp prefix is opt-in and cannot be selected through a recipe measurement.

## Minimum viable recipe

```json
{
  "schema": 1,
  "id": "steam.105600",
  "title": "Terraria",
  "dx_version": "d3d9",
  "min_macos": "14.0",
  "renderer": "wined3d",
  "compatibility": "platinum"
}
```

## Recommended shape (Steam title)

```json
{
  "schema": 1,
  "id": "steam.2358720",
  "title": "Black Myth: Wukong",
  "icon_url": "https://cdn.cloudflare.steamstatic.com/steam/apps/2358720/header.jpg",
  "dx_version": "d3d12",
  "min_macos": "14.0",
  "renderer": "d3dmetal",
  "env": { "WINEESYNC": "1" },
  "compatibility": "silver",
  "notes": "First launch compiles shaders for several minutes."
}
```

## Review criteria

PRs are reviewed against these rules; violations block merge.

1. The recipe must decode and pass `RecipeValidator` (id shape, semantic
   version, installer/platform agreement, winetricks token shape, registry
   path prefix, and the renderer compatibility table above).
2. `id` must be unique across all shipped recipes.
3. `title` must match the canonical title on the platform (Steam store page,
   GOG product page). No fan translations in `title`; put translated names
   in `notes` if you want them visible.
4. Recipes for games that require DRM circumvention, piracy, or cracked
   installers are rejected without exception.
5. Recipes for games with kernel-level anti-cheat (EAC/BattlEye kernel mode,
   Vanguard) that results in bans may still be accepted, but the `notes`
   field must warn users explicitly. The `compatibility` tier must reflect
   the anti-cheat outcome.
6. `notes` must be written in neutral, factual English. UI-facing Chinese
   translation is handled by the app's localization layer, not per-recipe.

## Testing your recipe locally

1. Build MacBottleKit: `cd MacBottleKit && swift build`.
2. Run the unit tests: `swift test` (see `docs/ARCHITECTURE.md` for test
   structure).
3. Run the app from Xcode and confirm your recipe appears in the bottle's
   recipe picker.
