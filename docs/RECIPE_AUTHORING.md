# Writing a Recipe

A recipe is a single JSON file describing how to run a specific Windows game
on macOS via a MacBottle bottle. It is the smallest unit of contribution
that makes MacBottle better for everyone: one game, one file, no Swift.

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

## Schema (v1)

| Field | Type | Required | Notes |
| --- | --- | --- | --- |
| `schema` | integer | yes | Must be `1`. |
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
