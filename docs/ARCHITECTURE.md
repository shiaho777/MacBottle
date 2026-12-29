# MacBottle Architecture

[Game library](#game-library) · [Launch sequence](#from-selection-to-launch) · [Engines](#wine-engine-abstraction) · [Renderers](#renderer-routing) · [Runtime measurements](#frame-measurements) · [Tests](#testing)

| When working on… | Start in… |
| --- | --- |
| List, search, favorites, game details | [MacBottle/Views/Games](../MacBottle/Views/Games) |
| Opening files, ZIPs and installers | [FileOpenView](../MacBottle/Views/FileOpenView.swift) and [GameEntry](../MacBottleKit/Sources/MacBottleKit/NativeBridge/InstallerStaging.swift) |
| Catalog, covers, download validation, saved games | [MacBottleKit/Sources/MacBottleKit/Games](../MacBottleKit/Sources/MacBottleKit/Games) |
| Bottle selection and creation | [BottleVM](../MacBottle/View%20Models/BottleVM.swift) |
| Program execution and results | [Program](../MacBottleKit/Sources/MacBottleKit/Extensions/Program+Extensions.swift), [LaunchEnginePolicy](../MacBottleKit/Sources/MacBottleKit/WineEngine/LaunchEnginePolicy.swift) and [ProgramRunFinalizer](../MacBottleKit/Sources/MacBottleKit/Wine/ProgramRunFinalizer.swift) |
| Terminal launches and Finder thumbnails | [MacBottleCmd](../MacBottleCmd) and [MacBottleThumbnail](../MacBottleThumbnail) |

## Game library

**Discover Games** reads a bundled catalog and uses a newer valid cached revision when one exists. **My Games** reads the local registry. The list of available downloads excludes matching library IDs and ZIP digests. A title can therefore disappear from Discover as soon as the user imports a matching local archive.

```mermaid
flowchart TD
    A["Local folder or EXE"] --> B["Find the launch file"]
    C["Local ZIP"] --> D["Validate and extract ZIP"]
    E["Discover Games"] --> F["Fetch publisher ZIP and check size and SHA-256"]
    F --> D
    D --> B
    B --> J["My Games"]
    H["EXE or MSI installer"] --> I["Run installer in a bottle and locate the installed EXE"]
    I --> J
    J --> G["First play or Prepare for Offline Play"]
    G --> K["Reuse a linked environment or create a private one"]
    K --> L["Check runtime dependencies"]
    L --> M["Play the EXE or finish offline preparation"]
```

### Files on disk

The app uses `~/Library/Application Support/app.macbottle.MacBottle/` for the following data. The CLI and other targets may have different bundle identifiers.

| Path relative to the app directory | Owner and lifecycle |
| --- | --- |
| `installed-games.json` | [InstalledGameRegistry](../MacBottleKit/Sources/MacBottleKit/Games/InstalledGameRegistry.swift) stores a stable game ID, the selected EXE, favorites, package metadata and environment links. A pending record reserves a URL without creating a Wine prefix. Older records retain their original paths. |
| `Games/downloads.json` | [DownloadCenter](../MacBottle/Views/Games/GameInstaller.swift) stores queue history. On restart unfinished jobs become interrupted. A retry uses the current catalog. |
| `Games/<UUID>/` | [GamePackage](../MacBottleKit/Sources/MacBottleKit/Games/GamePackage.swift) extracts local and downloaded ZIPs here. The app keeps the folder after registration. Local folders and EXEs stay at their original paths. |
| `Games/catalog.json` | [GameCatalog](../MacBottleKit/Sources/MacBottleKit/Games/GameCatalog.swift) writes a validated, newer revision after a manual refresh. The bundled catalog remains available. |
| `Games/Covers/` | Verified cover updates are cached by digest and filename. The app can fall back to a bundled image. |

The [catalog](GAME_CATALOG.md#maintaining-the-game-catalog) describes downloads. It cannot supply shell commands, registry edits or environment variables. Launching a saved game requires its files, bottle and runtime. It does not require a catalog refresh.

## From selection to launch

1. `GameOpener` handles Finder, drag and drop, the file picker and the download confirmation sheet. `DownloadCenter` accepts up to two concurrent downloads and deduplicates by catalog ID and ZIP digest. A completed download enters My Games before any setup prompt.
2. `GameEntry.discover` finds candidates. Local archives let users select the entry. Publisher downloads must contain the declared EXE at the exact relative path. Cancelling an unregistered extraction discards the temporary files.
3. `BottleVM` prepares the Wine prefix at first play, offline preparation or installation. A pending installer can be saved before the installed executable is known. On completion the app looks for the installed game, with a manual EXE picker as a fallback.
4. `Program.launchWithProgress`, `LaunchEnginePolicy` and `Wine.runProgram` use the selected executable and bottle. Offline preparation shares the Wine boot and dependency checks and leaves the game closed.
5. Switching a portable game to a fresh environment keeps its original prefix. The registry changes the binding after successful preparation and retains the previous URL for switching back. Shared settings and saves remain in the original prefix.
6. Removing a listing leaves files on disk. Storage offers a separate uninstall action for app-managed ZIP extractions. It checks directory ownership and references, moves the folder to Trash and rolls the move back if the registry write fails.
5. `ProgramRunFinalizer` records the result. Eligible matching runs inform future automatic selection. The library reads the last launch date from program settings.

## Earlier installations

The original `Recipe/` and `Recipes/` directories remain for saved programs and launch records. Old profile IDs resolve locally. The only catalog update is the user-initiated game list refresh. The Games screen does not present those settings as downloads. New imports do not search for a store ID or provision a store client. See the [legacy file reference](RECIPE_AUTHORING.md) when maintaining old records.

## Wine engine abstraction

The [WineEngine protocol](../MacBottleKit/Sources/MacBottleKit/WineEngine/WineEngine.swift) isolates engine selection and installation details. `CrossOverEngine` handles the inherited Whisky/CrossOver layout. `LocalPathEngine` points to a local engine root, including packages installed from the signed manifest. Tests can substitute a temporary engine without touching the user's install.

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
`dx_version`/`renderer` pairs when loading profiles.

### Engine distribution integrity

The [signed engine catalog](ENGINE_DISTRIBUTION.md) supplies archive URLs and expected digests. `EngineDownloadService` compares a pinned digest with the downloaded file before installation. For legacy downloads without an expected digest, `EngineArchiveTrustStore` records the first digest and flags later changes. These paths have different trust guarantees.

The assistant can download the open-source Gcenx build, import a compatible local build or reuse an existing Whisky engine when detected. `EngineFallbackCatalog` provides a pinned Gcenx release when a matching signed package is unavailable. For native experiments, see [building ARM64 Wine](../scripts/build-wine-arm64.sh) and [the validation notes](RUNTIME_VALIDATION.md#arm64-wine).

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

The [Wine directory](../MacBottleKit/Sources/MacBottleKit/Wine) hosts the pieces that make launches reliable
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

Run `swift test` in `MacBottleKit/`. The importer and catalog tests live in `InstallerStagingTests.swift`. `InstalledGameRegistryTests.swift` covers persistence and migration. See [the archive checks](GAME_CATALOG.md) for the optional test against local Windows ZIPs.
