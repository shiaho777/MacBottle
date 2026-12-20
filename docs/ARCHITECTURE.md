# MacBottle Architecture

This document describes how MacBottle is organized, what each module owns,
and where a contributor should start reading.

## Origins

MacBottle is a fork of [Whisky](https://github.com/Whisky-App/Whisky), an
archived SwiftUI-based Wine wrapper for macOS. The core bottle management,
Wine invocation, and PE parsing code are inherited from Whisky with minimal
changes. The visible differences are:

- The **Recipe** subsystem — new to MacBottle, and the reason this project
  exists as a distinct fork.
- Branding — bundle identifiers, update feed, product name.
- A GPL-3.0 compliance package — `NOTICE`, this document, `LICENSE` unchanged.

## Module map

| Path | Role |
| --- | --- |
| `MacBottle/` | Top-level macOS app target — AppDelegate, Views, Assets, localization |
| `MacBottleKit/` | Core library consumed by app and CLI (SwiftPM package) |
| `MacBottleKit/Recipe/` | MacBottle-only: recipe types, loader, applier, remote sync |
| `MacBottleKit/Recipes/` | MacBottle-only: shipped recipe JSON files |
| `MacBottleKit/WineEngine/` | MacBottle-only: `WineEngine` protocol, `CrossOverEngine`, catalog, launch policy |
| `MacBottleKit/Bottle/` | Bottle / Program / BottleSettings models |
| `MacBottleKit/Wine/` | Wine command invocation (uses WineEngine), launch coordinator, run logs |
| `MacBottleKit/NativeBridge/` | MacBottle-only: native Steam install path — `SteamCMDEngine` (login, app_update, validate, progress), `ChunkedDownloader`, `DepotStore`/`ContentStore`, `SteamClientSeeder`, VDF parser. Drives `Views/Recipe/GameInstaller`. |
| `MacBottleKit/PE/` | Windows PE file parser (imports, architecture, graphics API) |
| `MacBottleKit/Extensions/` | Foundation extensions |
| `MacBottleCmd/` | CLI companion |
| `MacBottleThumbnail/` | Finder thumbnail extension for PE files |
| `docs/` | This directory and recipe authoring guide |

Do not rename the Swift modules yet. Whether and when to rename `Whisky`
to `MacBottle` internally is an open decision tracked in Track D of
`PROJECT_PLAN.md`; the affected targets are listed in `MIGRATION.md`.

## Runtime flow of a game launch

1. **User picks a bottle** in the macOS app UI.
2. **User selects a `Program`** inside that bottle (a `.exe` path).
3. (MacBottle addition) **User optionally attaches a `Recipe`** matching
   the program. Recipes are discovered via `RecipeStore.shared.loadAll()`.
4. Launch pipeline builds the environment dictionary:
   - Start with `Program.generateEnvironment()`.
   - Merge `BottleSettings.environmentVariables(wineEnv:)`.
   - (MacBottle addition) Merge recipe overrides via
     `RecipeApplier.apply(recipe, to:)`. **Recipe wins on conflict.**
5. `Wine.runProgram(...)` spawns `wine <exe>` with that environment,
   through the engine selected by `LaunchEnginePolicy`.

The recipe layer is intentionally additive. If no recipe is attached, the
code path is identical to upstream Whisky.

## Recipe subsystem

See `docs/RECIPE_AUTHORING.md` for the file format. The Swift side spans
two layers.

**Data layer (MacBottleKit):**

| Type | Responsibility |
| --- | --- |
| `Recipe.swift` | `Codable` data model. No behaviour. |
| `RecipeStore.swift` | Merges bundled recipes (shipped inside the app) with remote recipes (cached under Application Support). Remote wins on conflict because it's the most recently accepted source of truth. |
| `RecipeApplier.swift` | Pure-function environment merger. Side-effect free so it is trivially testable. |
| `RemoteRecipeSource.swift` | Fetches the manifest (`_index.json`) and individual recipes from raw.githubusercontent.com with ETag conditional GET. Network is abstracted via a closure so tests inject canned responses. |
| `RecipeCache.swift` | On-disk snapshot of the last accepted remote manifest plus every cached recipe file. NSLock-guarded, atomic writes. |
| `RecipeSyncDiff.swift` | Pure function turning (newRemote, lastAccepted, knownRecipes) into a sorted list of `RecipeChange` values. No I/O. |
| `RecipeSyncService.swift` | Orchestrator: `check()` returns a diff, `apply()` downloads additions/updates and removes deletions, updates meta only after at least one change has landed on disk. |

**UI layer (Whisky app):**

| Type | Responsibility |
| --- | --- |
| `Views/Recipe/RecipeSyncController.swift` | `@MainActor ObservableObject` wrapping `RecipeSyncService` for SwiftUI. Checks run only on explicit user action from the toolbar button; re-entrant clicks while a check or apply is in flight are ignored. |
| `Views/Recipe/RecipeSyncView.swift` | Modal sheet with per-row checkboxes, a summary header, and a "Sync selected" footer button. Presented from `RecipeSyncToolbarButton` (the global toolbar item) only when the diff is non-empty — nothing interrupts the user if there are no changes. |

Design choices worth knowing:

- **JSON, not YAML.** Foundation ships `JSONDecoder`; adding a YAML
  dependency would couple every build to a third-party parser.
- **Resources ship via SwiftPM `.copy("Recipes")`.** At build time, SwiftPM
  copies the whole `Recipes/` tree into `WhiskyKit_WhiskyKit.bundle` so
  `Bundle.module.url(forResource: "Recipes", ...)` finds it.
- **Strict on decode, lenient on missing directory.** A malformed recipe is
  logged and skipped so a single bad file does not break the rest of the
  set. The generated `_index.json` is filtered from the scan so the manifest
  never gets mistaken for a recipe.
- **Recipe wins on env conflict.** A recipe is a narrower, community-vetted
  source of truth than bottle defaults. Users who disagree can detach the
  recipe.
- **No GitHub Contents API.** Unauthenticated requests are rate-limited to
  60/hour. Instead the client reads a single `_index.json` manifest
  (regenerated by CI on every merge to `main`) and fetches recipe files
  directly from the raw.githubusercontent CDN, where rate limits are
  effectively unbounded for public repositories.
- **Downloads are integrity-checked.** Each manifest entry carries a
  SHA-256 hex digest of the recipe's raw bytes, computed by the generator
  script at manifest-build time. `RemoteRecipeSource.fetchRecipe` hashes
  the downloaded bytes and refuses anything that does not match before the
  JSON ever reaches the decoder, so corruption or CDN cache poisoning
  surfaces as a loud per-recipe failure instead of silently landing in a
  bottle. Entries without a digest (manifests generated before the field
  existed) skip verification, which keeps old manifests working. Because
  the manifest is served from the same origin as the files it describes,
  this defends against corruption and poisoning but not against a full
  repository compromise — a signed manifest held under a release key
  remains follow-up work.
- **The accepted baseline is incremental.** Only changes that actually
  landed on disk enter `meta.index` — upserting the remote entry for
  successful added/updated outcomes and deleting the entry for successful
  removals. Rejected, unselected, or failed changes stay out of the
  baseline, so the next check re-surfaces them. The ETag is only saved
  when the baseline covers the full remote index; while outstanding
  changes remain, the ETag is cleared so the next check re-fetches and
  re-presents the diff. A fully-failed apply leaves the previous state
  intact.
- **Apply-time side effects have their own type.** `RecipeApplier` stays a
  pure environment merge. `RecipeProvisioner` owns winetricks and registry
  writes: it runs once per bottle-recipe pairing, keeps a per-bottle receipt
  so a failed run resumes at the last completed step, and fingerprints only
  the side-effect payload (an env-only recipe edit does not reinstall
  anything).

## Wine engine abstraction

The `WineEngine` protocol under `MacBottleKit/Sources/MacBottleKit/WineEngine/`
isolates everything about "which Wine build this install uses" into a single
type. Today two concrete implementations ship — `CrossOverEngine` (the
Whisky/CrossOver-derived packaging) and `LocalPathEngine` (a locally
installed engine root, used for the D3DMetal path) — and the reason to keep
the abstraction is that:

- It turns a future engine swap into a one-line change
  (`WineEngineRegistry.shared.setCurrent(...)`) rather than a repo-wide
  find-and-replace.
- Tests substitute a `FakeEngine` pointing at the system temp directory,
  which makes it safe to exercise the engine-dependent paths without
  touching the user's real install.
- It separates the GPL-clean, MacBottle-authored interface from the
  CrossOver-derived binary distribution, which is useful if the project ever
  ships a pure upstream Wine variant with different licensing.

A program's explicit engine selection takes precedence over the bottle policy.
For automatic launches, `LaunchEnginePolicy` uses the bottle pin, recipe,
PE imports, runtime profile and bottle settings. The resolved engine follows
the launch through provisioning, prewarming and process creation. The
terminal command and exported shortcuts enter the same launch path through
`MacBottleCmd run`. Each recorded file launch stores the configured runtime.
A replay uses its recorded recipe and requires the recorded engine version.

See the implementation plan, upstream comparisons, hardware results and probe
instructions in [Runtime validation](RUNTIME_VALIDATION.md).

`EngineInstaller` is preserved as a thin shim forwarding to
`WineEngineRegistry.shared.current`, so every existing call site keeps
working. New code should call the registry directly.

`EnginePackageCatalog` is the manifest-driven layer above the protocol.
It reads signed `engine-manifest.json` entries, picks the newest
compatible release per engine (native arm64 wins ties, x86_64 stays
visible through Rosetta), and materializes each as a `LocalPathEngine`
in `Engines/<engine_id>/`. `EnginePackageInstaller` downloads and
verifies the archive, then dispatches on the manifest's
`install_layout`. The catalog is metadata-first: adding an engine is a
signed manifest entry plus an archive, not a new Swift subclass.

### Renderer routing

`RecipeRenderer` has six values and they map to six different stacks:

| Recipe value | Path |
| --- | --- |
| `d3dmetal` | D3D11/12 → Apple D3DMetal → Metal (closed source, local GPTK) |
| `dxvk` | D3D9/10/11 → DXVK → Vulkan → MoltenVK → Metal |
| `dxmt` | D3D11 → DXMT → Metal directly (optional `DXMT/` payload) |
| `vkd3d` | D3D12 → vkd3d-proton → Vulkan → MoltenVK → Metal (optional `VKD3D/` payload) |
| `moltenvk` | the game's own Vulkan renderer → `winevulkan` → MoltenVK → Metal |
| `wined3d` | D3D → OpenGL → Metal via Wine's built-in translator |

The renderer deployment validates architecture-specific DLLs before enabling
their overrides. Some DXVK packages use Wine's built-in DXGI. A prefix-local
receipt identifies the engine, renderer and managed files. A journal retains
the previous files through a switch and supports recovery after an interruption.
The run log distinguishes a requested renderer from the configured path.

macOS has no Apple-supplied Vulkan driver, so "native Vulkan" means
MoltenVK, not a vendor ICD. `RendererEnvironment` applies conservative
`MVK_CONFIG_*` defaults, discovers `MoltenVK_icd.json`, and guarantees a
`vulkan-1=b` override so a stale DXVK-style override cannot shadow the
loader. `DXVKGameConf` writes its per-game config under Application
Support and passes it via `DXVK_CONFIG_FILE`; the game directory is never
modified, and a user-authored `<exe>.conf` still wins on DXVK's
documented precedence. `RecipeValidator` rejects contradictory
`dx_version`/`renderer` pairs at load and sync time.

### Engine distribution integrity

`EngineDownloadService` downloads through `ChunkedDownloader` (resumable,
bounded parts, streaming SHA-256), verifies the archive is a readable
tar.gz, and consults `EngineArchiveTrustStore` before replacing a
known-good archive. The trust store is trust-on-first-use: it cannot
authenticate the first download, but it turns every later silent
replacement into an explicit user decision. `Tar.untar` extracts into
staging, rejects `..`/absolute entries, resolves every path with
`realpath(3)` to catch symlink escapes, and swaps top-level items into
place with rollback. Download URLs and digests come from
`engine-manifest.json`, which is Ed25519-signed and verified against
`MBEngineManifestPublicKey` before use; an unsigned or tampered manifest
falls back to the digest compiled into the binary (see
`docs/ENGINE_DISTRIBUTION.md`).

The archived upstream feed (`https://data.getwhisky.app/Wine/Libraries.tar.gz`)
returned 404 as of 2026-11. The setup flow therefore treats the network
as optional: it can import a local Wine build, reuse an existing
Whisky/CrossOver `Libraries` folder, download a pinned open-source Wine
11.21 build from `Gcenx/macOS_Wine_builds` (SHA-256 verified, x86_64,
no D3DMetal/DXVK), or build a native ARM64 engine with
`scripts/build-wine-arm64.sh`. Self-owned distribution is a release
blocker, not a nice-to-have.

### Architecture generalization and the ARM64 engine slot

The engine layer is architecture-parametric. `WineArchitecture` detects
`<arch>-unix` module directories (`x86_64-unix`, `aarch64-unix`) instead of
hardcoding one, and `WineEngineCatalog` registers a third slot,
`upstream-arm64`, resolved at `Engines/upstream-arm64`. A native aarch64
Wine build removes Rosetta from the Wine host process and runs ARM64
Windows binaries natively. It does **not** run x86_64 PEs by itself:
those still need Rosetta 2's whole-process translation or a userspace
emulator such as FEX/Box64. The historical 0.06 s vs 2.17 s JVM reading
was a startup-latency observation, not a per-frame tax; the
steady-state attribution below finds no measurable engine overhead.

`EngineImportService` installs a user-provided build (folder or tar.gz)
into that slot: it validates `Wine/bin` plus at least one `<arch>-unix`
directory, stages the copy, writes `WhiskyWineVersion.plist` when the
build lacks one (probing `wine --version`), and swaps atomically. The
Settings import button and both engine pickers enumerate `allEngines()`,
so new slots appear without further UI work.

`scripts/build-wine-arm64.sh` builds a native aarch64 Wine from the
public macOS ARM64 port (llvm-mingw toolchain, JIT-entitlement signing)
and packages it as `wine-arm64.tar.gz` ready for the import channel. Two
macOS 26 compatibility patches (`scripts/patches/`) make the runtime
actually boot: the x18 TEB restore no longer reads the pthread direct-TSD
array (Apple moved keys to an indirect table, so the asm fast path read
null), and the deferred x18-repair window covers TEB-offset-sized
addresses up to 0x8000. With them, `wineboot --init` and `wine cmd` run
and 64K-aligned PEs execute. Remaining gap: 4K-aligned MSVC images pay an
unbounded W^X page-flip cost when .text and .data share a 16K host page
(issue #100). Attribution follow-up (`scripts/benchmarks/`,
M4 Pro / macOS 26): holding the workload byte-identical while varying
only the store target (register / .data / heap / secondary-thread stack)
shows **zero measurable engine overhead** — every variant matches native
within noise. The earlier cpu-loop 1.25× reading was a stack-resident-
volatile artifact that slows both environments and is not engine tax.
The real residuals are the user-space heap implementation (heap-touch
3.1×, wine-upstream territory since JVM TLABs bypass it) and the 4K-
aligned-image W^X flip-storm (issue #100).

### Java games and translation cost

A Windows x86-64 JVM on Apple Silicon incurs translation overhead. Two programs launched from the same bottle can need very different heap sizes, collectors, native libraries and Java versions.

MacBottle supplies a 64 MiB initial heap when launching an unconfigured Java executable directly. JVM options in the environment, explicit tuning arguments and argument files take precedence. The JVM can expand its heap or direct buffers to meet demand. A Windows launcher that starts its own JVM controls that process. It inherits the user's environment. Measurements and compatibility probes are in the [benchmark notes](../scripts/benchmarks/README.md#java-footprint-and-dxvk-frame-pacing).

### Native Java launch

A runnable JAR or a Windows wrapper with an appended JAR can use **Run with macOS Java** in program details. **Use macOS Java for normal launches** also applies that choice to pins, shortcuts and the CLI. Wine remains the default, including for games that depend on Windows DLLs.

- Automatic JDK selection checks the entry class's bytecode version, then considers matching bundled LWJGL libraries, native architecture and JDK version. A pinned JDK is used until the user changes it. A missing pin produces a launch error.
- MacBottle locates the embedded ZIP directory by reading the tail of the executable and validating the referenced headers. It streams the JAR to a temporary file and publishes it atomically. Later launches reuse the extraction while the source fingerprint matches.
- The process starts in the program's directory with its saved arguments and environment. Child Java processes can locate the selected JDK through `JAVA_HOME` and `PATH`. Each launch has a separate log in `~/Library/Logs/<bundle>/NativeJava/` and propagates the Java process exit status. The launcher controls its own game data and native library selection.

For JARs whose entry class calls GLFW window initialization or starts a libGDX LWJGL3 application, the launcher passes the macOS first-thread option to that invocation. A desktop-toolkit entry point keeps its existing thread policy. MacBottle reads the main manifest section, its local JAR class path and LWJGL platform entries to report missing graphics libraries for the chosen JDK. Explicit library paths remain usable. Dynamic class loaders, launcher-spawned games and externally installed libraries can require manual configuration. An embedded JAR with a manifest class path runs from its original wrapper so Java resolves its relative dependencies from the correct directory.

**Reclaim idle Java heap** is an opt-in setting per program. Native launches on HotSpot JDK 17 or newer can ask G1 to reclaim unused heap after periods without a collection. The profile keeps the existing 64 MiB initial heap and leaves the maximum heap to the JDK. The run log records when the profile is applied or when the runtime or explicit JVM settings take precedence.

**Limit Java garbage collection workers** is an opt-in setting for native HotSpot 17 or newer on Macs with at least eight logical CPUs. It selects G1 with up to four parallel GC workers and one concurrent worker. Programs that allocate frequently can spend less CPU time on GC. The run log records whether MacBottle applied the limit. This setting can be combined with idle heap reclamation. Custom JVM options take precedence.

**Record Java GC pauses** uses HotSpot's unified logging for the JVM that MacBottle starts. The run details show pause count, total duration, and longest pause, even when the captured text reaches its size limit. Explicit logging configuration takes precedence. A program can add `endUnixMs=<epoch milliseconds>` to a line such as `frametime=48.2 ms` to let MacBottle align the slowest frame with GC timestamps. The comparison uses the time reported by the game. Timestamps inferred from pipe reads remain available for the existing frame timeline.

**Cache Java classes for faster startup** records classes during a normal native Java launch. HotSpot 17–24 writes a dynamic AppCDS archive on exit. HotSpot 25 and later can produce an AOT cache in the same invocation. MacBottle keys the archive by the selected runtime, JVM options, executable and local manifest class path. It publishes a complete archive with its file metadata after a successful exit and keeps up to two versions per program in the macOS caches directory. A modified archive is rebuilt and Java's automatic sharing mode handles incompatible caches. Custom JVM settings take precedence.

### Frame measurements

Wine program launches and native Java launches sample explicit per-frame durations reported on stdout or stderr. For Windows EXEs that lose their standard handles under Wine's shell launcher, **Capture Windows program output** starts the EXE directly with its program directory as its working directory. This is a per-program diagnostic option. Each stream has its own bounded line buffer. Statistics continue after the 12 MiB text log fills and include the final unterminated line. Runs with at least 100 observations retain measurements even after a nonzero exit or a short session. The 90-second successful-session threshold belongs to the throughput observer.

An Instruments Game Performance Overview recording can attach Metal **On Display** durations to a finished run. The importer groups observations by recording, PID and layer. The run record preserves any samples reported by the game, and the log view can switch between the two sources. Instruments timestamps use the beginning of the recording as their reference.

Run details show the sample count, P95, P99, 1% low FPS, the exact longest sample, and frames over 33.3 ms. Percentiles and 1% low use a bounded histogram with 1,024 bins per doubling of frame time between 0.001 ms and 1,000,000 ms. Time windows start at 30 seconds and merge on long sessions to keep at most 240. Times are measured when MacBottle receives output. Buffered game output can arrive later than presentation. Games that do not report frame intervals have no frame statistics.

### DXVK frame pacing and state caches

The per-program DXVK frame limit defaults to the game's own settings. MacBottle passes an explicit cap through both the DXVK environment and the D3D9/DXGI configuration for older builds. Existing `DXVK_CONFIG_FILE`, a game's `dxvk.conf`, and explicit rate settings take precedence. Other rendering backends retain their own pacing. The measured CPU cost varies with the selected rate and renderer.

The DXVK frame queue setting offers limits of one, two, or three frames. New programs default to **Use game settings**, which leaves the queue policy to the game and DXVK. Existing profiles without a saved queue setting retain the previous one-frame limit. Generated files distinguish each queue limit, frame rate and compilation mode. A custom DXVK configuration takes precedence.

MacBottle defaults to synchronous shader compilation for bottles without a saved preference and preserves explicitly saved preferences. A program can choose synchronous or asynchronous compilation ahead of recipe, environment and bottle defaults. A custom DXVK configuration file takes precedence. Managed configuration expresses the choice in both the DXVK configuration and its environment, so legacy DXVK forks can honor synchronous mode even when their built-in game profile enables async.

For DXVK builds that use state caches, a writable directory inside the bottle is keyed by the engine build and the program's path inside that bottle. Moving the bottle keeps that identity. When a runtime snapshot is available, the cache directory also reflects the game build, operating system, chip, GPU, graphics backend and runtime components. MacBottle seeds the directory from its previous cache location or from an existing game-side cache on first use. A user-defined cache directory or disabled cache takes precedence.

## Launch experience layer

The `MacBottleKit/Wine/` folder hosts the pieces that make launches reliable
on real hardware, each independently testable:

- `ProgramLaunchCoordinator` — owns the launch lifecycle and status flow.
- `RuntimeLaunchOptimizer` — profiles the executable to detect legacy
  32-bit binaries and other launch-affecting traits.
- `D3DMetalCapability` — detects whether a local GPTK/D3DMetal bridge is
  available before offering the D3DMetal path.
- `DisplayPolicy` — decides display-related launch behavior.
- `ProgramRunLogStore` — persists per-run logs surfaced in the UI.
- `BottleForceStop` — host-side force stop for frozen Wine runtimes.

## Testing

Unit tests live under `MacBottleKit/Tests/MacBottleKitTests/`. MacBottle-added
tests use the `Recipe*` prefix (recipes, sync, cache, diff) or descriptive
suffixes for the launch layer (launch coordinator, runtime optimizer, engine
policy, display policy, run log store). `RecipeApplier` should have 100%
line coverage because every game launch goes through it.

## Current state and what's next

- v0.5 (remote recipe sync) shipped: the data layer (`RecipeCache`,
  `RemoteRecipeSource`), the sync engine (`RecipeSyncService`), and the
  diff UI (`RecipeSyncView` + `RecipeSyncToolbarButton`) are all live.
  See `PROJECT_PLAN.md` for the v0.5.1–v0.5.3 sub-phase breakdown.
- v0.7 added the native install-and-play flow: `NativeBridge/` (SteamCMD
  engine, chunked downloader, depot/content stores) plus
  `Views/Recipe/GameInstaller` and `GameDetailSheet`. This is the largest
  undocumented-in-README subsystem; this module map is its canonical entry
  point for contributors.
- The engine layer (`WineEngine` protocol, `CrossOverEngine`,
  `LocalPathEngine`, `LaunchEnginePolicy`) is in place. v0.6's goal of a
  second concrete engine (pure upstream Wine or GPTK2) is still open.
- The CI RecipeLint workflow validates the entire `Recipes/` tree through
  the real `Recipe` Swift type, so schema evolution only requires editing
  `Recipe.swift` and migrating existing recipes. The `installer` and
  `main_exe` fields (added for the install flow) are optional and
  documented in `docs/RECIPE_AUTHORING.md`.
