# Native ARM64 Wine A/B benchmarks

Same-source, same-CPU comparison of aarch64 PE execution under the native
ARM64 Wine build (see `scripts/build-wine-arm64.sh`) versus a plain macOS
arm64 binary. Both builds use identical source and `-O2`; the PE build is
64K section-aligned because 4K-aligned images hit the W^X flip-storm of
issue #100.

Measured on M4 Pro / macOS 26 (2026-09-03):

| benchmark    | native arm64 | arm64 Wine PE | ratio |
|--------------|-------------:|--------------:|------:|
| cpu-loop 2e8 | 0.361–0.389 s | 0.460–0.470 s | ~1.25× |
| heap-touch   | 0.0059 s | 0.0181 s | ~3.1× (wine PE-heap + page-protection path) |

**Engine-overhead attribution (decisive).** A follow-up matrix (`pureloop.c`,
`storeloop.c`, `vastore.c`, `thrloop.c`) holds the 2e8-iteration workload
identical (same checksum) while varying only where the per-iteration store
lands:

| store target | native | ARM64 Wine | delta |
|---|---:|---:|---:|
| register only | 0.2063 s | 0.2045 s | ~0% |
| .data (volatile) | 0.2049 s | 0.2055 s | ~0% |
| heap / VirtualAlloc | 0.2064 s | 0.2064 s | 0% |
| secondary-thread stack | 0.2082 s | 0.2041 s | ~0% |

The execution engine itself has **zero measurable overhead** — decode,
branch prediction, and page attributes under the ARM64 engine are
indistinguishable from native. The earlier cpu-loop 1.25× was an artifact of
its stack-resident volatile store, a pathological case for both environments
(native 0.36–0.39 s, Wine 0.46 s); do not read it as engine tax.

For reference, the same workload shape as Java (HeapTouch3) measured earlier:
native ARM64 JVM 0.06 s vs x86_64 JVM under Rosetta in the x86_64 engine
2.17 s — a 36× translation tax. Executing native aarch64 PE code under the
ARM64 Wine engine removes ≈100% of that gap at the execution-engine level;
the only measured residuals are the user-space heap implementation (heap-touch
3.1×, see below) and the stock-MSVC-image W^X issue (#100).

Build commands:

    # native
    clang -O2 cpuloop.c -o cpuloop-native

    # PE (64K-aligned)
    llvm-mingw/bin/aarch64-w64-mingw32-clang -O2 \
        -Wl,--section-alignment=65536 -Wl,--file-alignment=65536 \
        cpuloop.c -o cpuloop-64k.exe

Run the PE build in a prefix of the ARM64 engine (`wine C:\\bench\\cpuloop-64k.exe`).

## Phase breakdown (heap-touch residual)

`heapphase.c` splits the 3.1× into phases (8-round averages, 128 MiB/round):

| phase | native | ARM64 Wine | ratio |
|-------|-------:|-----------:|------:|
| alloc (16384×8 KiB) | 1.6 ms | 6.6 ms | 4.1× |
| memset | 3.8 ms | 6.3 ms | 1.7× |
| walk (stride 64) | ~0 | ~0 | — |
| free | 0.8 ms | 2.9 ms | 3.6× |

Isolated alloc/free throughput (200k×4 KiB, `alloconly.c`): 15 ns/op native vs
34 ns/op under Wine (2.2×). The per-op delta (~19 ns) is msvcrt/NTDLL user-space
heap implementation cost — no wineserver round-trips involved (a syscall RTT
would be ~10 µs). JVMs manage their own heaps (TLAB), so this residual barely
affects real Java startup; optimizing it is wine-upstream territory.

## Java footprint and DXVK frame pacing

Measured on an M4 Pro with 24 GB of unified memory, macOS 26.6.2 and Wine 11.10, on 2026-12-02. Each comparison reused the same compiled workload and an isolated bottle. Memory measures the maximum resident set of the timed process using macOS `/usr/bin/time -l`. CPU time comes from the JVM or Windows process and can exceed elapsed time on multiple cores. Measurements exclude other processes, the compositor and GPU power.

### Game logic on matching JREs

[Mario AI Framework at b0f01f2](https://github.com/amidos2006/Mario-AI-Framework/tree/b0f01f224f868cdedf6a4b1f75ecc4c7a1f53545) supplied the game engine, first original level and deterministic Sergey Karakovskiy agent. Each invocation of `MarioLevelProbe` ran 40 attempts with rendering disabled. All invocations produced the same 13,960 game ticks and zero wins. The table gives medians of five fresh processes per configuration in interleaved order. Both JREs were Temurin 17.0.20.1+1. CPU and elapsed time cover the 40 attempts.

| Configuration | Peak RSS | Process CPU time | Elapsed |
| --- | ---: | ---: | ---: |
| Windows x64 in Wine, previous flags | 439 MiB | 2,050 ms | 834 ms |
| Windows x64 in Wine, current direct Java defaults | 259 MiB | 1,990 ms | 803 ms |
| macOS arm64, current native Java defaults | 177 MiB | 557 ms | 205 ms |

To reproduce, compile against the pinned upstream source and copy the output directory and the level into an isolated bottle. Launch the same classes with both JREs.

```sh
javac --release 17 -sourcepath "$MARIO_FRAMEWORK/src" -d classes MarioLevelProbe.java
cp "$MARIO_FRAMEWORK/levels/original/lvl-1.txt" classes/level.txt
/usr/bin/time -l "$MAC_JRE/bin/java" -Xms64M -cp classes MarioLevelProbe classes/level.txt
/usr/bin/time -l "$WINE" "$WIN_JRE/bin/java.exe" -Xms64M -cp 'C:\classes' MarioLevelProbe 'C:\classes\level.txt'
```

For the former Windows settings, omit the explicit `-Xms64M` and set `_JAVA_OPTIONS` for that invocation to the following value.

```text
-Xms512M -Xmx4096M -XX:+UseG1GC -XX:MaxGCPauseMillis=40 -XX:MaxMetaspaceSize=256m -XX:ReservedCodeCacheSize=128m -XX:MaxDirectMemorySize=256M -Xss1m -XX:+UseStringDeduplication
```

### Allocation pressure and direct buffers

`JvmFrameProbe` cycles through 192 live chunks of 384 KiB each. Each fresh process runs 400 warm-up iterations and 2,400 measured iterations. The wall and CPU totals include the warm-up. P99 measures individual allocation iterations after warm-up. Three interleaved runs under the same Windows JRE produced checksum 30,985 for every configuration.

| Windows JVM | Initial committed heap | Peak RSS | Process CPU time | Elapsed | P99 allocation iteration |
| --- | ---: | ---: | ---: | ---: | ---: |
| Previous flags | 512 MiB | 791 MiB | 2,360 ms | 564 ms | 0.940 ms |
| Current defaults | 64 MiB | 648 MiB | 930 ms | 369 ms | 0.616 ms |

Individual runs varied. The longest single iteration across the three current runs was 46.2 ms, versus 34.4 ms with the previous settings. This workload does not measure presented frames. The separate direct-buffer probe wrote to a 300 MiB direct buffer successfully with the current defaults. The previous 256 MiB direct-memory limit raised an `OutOfMemoryError` on the same VM. Runtimes and collectors respond differently to heap constraints. [Oracle G1 tuning guide](https://docs.oracle.com/en/java/javase/21/gctuning/garbage-first-garbage-collector-tuning.html)

```sh
javac --release 17 -d classes JvmFrameProbe.java
/usr/bin/time -l "$WINE" "$WIN_JRE/bin/java.exe" -Xms64M -cp 'C:\classes' JvmFrameProbe
"$WINE" "$WIN_JRE/bin/java.exe" -Xms64M -cp 'C:\classes' JvmFrameProbe direct
```

### Presented frames with DXVK

`d3d11-present.c` creates a 480 × 320 window, clears a render target and calls `Present(0, 0)`. It warms up for one second and times four more seconds. Three interleaved runs per rate used the standard MacBottle CLI and DXVK 1.10.3-20230507-async. The table gives medians. A process using one logical CPU continuously reads 100%.

| Program setting | Presents per second | Process CPU | P95 interval between presents |
| --- | ---: | ---: | ---: |
| Use game settings | 197.13 | 29.69% | 15.11 ms |
| 30 FPS | 30.00 | 21.57% | 33.54 ms |
| 60 FPS | 59.80 | 38.50% | 18.94 ms |

Both limits reached the requested rate. Only the 30 FPS limit reduced CPU time per second in this scene. The D3D11 log confirmed that the renderer read the requested DXGI setting. Wine file tracing also confirmed that the bundled DXVK opened its migrated state cache on the next run. This scene clears a buffer without compiling a game's shaders, so it cannot quantify shader stutter. [DXVK configuration](https://github.com/doitsujin/dxvk/blob/v1.10.3/dxvk.conf)

Compile the probe with an x86-64 MinGW toolchain. Place the executable in a writable test directory, enable the DXVK renderer in the bottle, set the cap in program details and launch it through MacBottle.

```sh
x86_64-w64-mingw32-gcc -O2 -ffreestanding -nostdlib -mwindows -Wl,--entry,entry \
  d3d11-present.c -ld3d11 -luser32 -lkernel32 -o present.exe
MacBottleCmd run --by-path "$WINEPREFIX" "$WINEPREFIX/drive_c/probe/present.exe"
```

Each run replaces `present.bin` beside the executable. Its first three little-endian 64-bit integers are the performance-counter frequency, process CPU time in 100 ns units and frame count. The remaining integers are the interval per frame in counter ticks. Divide the number of frames by the sum of the intervals in seconds for presents per second.

### Native Java graphics and slow frames

Build `FrameWindowProbe.java` with a JDK 17 or newer. Inside a test bottle's game directory, place the LWJGL 3.3.6 modules `lwjgl`, `lwjgl-glfw` and `lwjgl-opengl` and their matching platform JARs in `lib/`. On Apple silicon, use the `natives-macos-arm64` classifier for all three modules. Put the source alongside `lib/` and run the following commands there.

```sh
mkdir -p classes
javac --release 17 -cp 'lib/*' -d classes FrameWindowProbe.java
printf 'Manifest-Version: 1.0\nMain-Class: FrameWindowProbe\nClass-Path:' > probe.mf
printf ' %s' lib/*.jar >> probe.mf
printf '\n\n' >> probe.mf
jar cfm FrameWindowProbe.jar probe.mf -C classes FrameWindowProbe.class
```

Choose native Java in the probe's program details and launch it. A successful run reads 120 pixels and prints checksum 15,300. Add `--stress` in program arguments and launch again. This pauses the first and penultimate frames and writes over 13 MiB of output after frame two. The run log should retain all 120 frame measurements, including both pauses, after text capture reaches its size limit. To test missing dependencies, move the GLFW platform JAR out of `lib/` and relaunch the same probe.

### Heap reclamation after a scene unloads

`JvmIdleHeapProbe` allocates 480 MiB of scene assets, drops references to 416 MiB, and runs 300 iterations paced at 120 Hz. It pauses for 12 seconds and resumes the same workload. Each memory line reports MiB and cumulative process CPU milliseconds. The active and resumed phases report elapsed P99, maximum interval and process CPU milliseconds. A complete run prints `check=11356`.

```sh
javac --release 17 -d classes JvmIdleHeapProbe.java
java -Xms64M -cp classes JvmIdleHeapProbe
java -Xms64M -XX:+UseG1GC -XX:G1PeriodicGCInterval=5000 -cp classes JvmIdleHeapProbe
```

Sample the process with `footprint --noCategories --pid <pid>` during the idle period for memory that macOS charges to it. The JVM's committed heap includes pages that may not contribute to the process footprint. The probe's paced iterations exercise allocation and scene transitions without rendering. [HotSpot G1 tuning guide](https://docs.oracle.com/en/java/javase/21/gctuning/garbage-first-g1-garbage-collector1.html)

On an M4 Pro with Corretto 21.0.9, three fresh processes per configuration ran in interleaved order. Physical footprint was sampled with macOS `proc_pid_rusage` immediately after the idle phase. Each row shows the median unless the column says otherwise.

| G1 configuration | Idle-end physical footprint | Idle-end committed heap | CPU time during 12 seconds idle | P99 after resuming | Longest resumed iteration across runs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Defaults | 574 MiB | 1,080 MiB | 4.0 ms | 13.49 ms | 17.44 ms |
| Periodic reclamation, 5 s interval | 328 MiB | 336 MiB | 15.8 ms | 12.51 ms | 13.18 ms |

The three periodic runs ended idle at 328, 313 and 421 MiB of physical footprint. The corresponding committed heaps were 336, 320 and 1,320 MiB. Reclamation depends on the timing and results of collections. MacBottle exposes the profile under the native Java settings for each game and honors explicit JVM options.

### Finding GC activity during a slow frame

Enable **Record Java GC pauses** for the native `FrameWindowProbe` build. With `--gc-stall --stress`, the probe does pixel validation on each frame, inserts a render-loop sleep and requests a full collection in frame 118. It also fills the text log early in the run. Disable the explicit collection with `JDK_JAVA_OPTIONS=-XX:+DisableExplicitGC` and use only `--gc-stall` for the control. Each row shows the range from two runs with G1.

| Runtime and workload | Slowest reported frame | Time overlapping logged GC |
| --- | ---: | ---: |
| Corretto 21.0.9, sleep and full collection | 213.9–220.7 ms | 25.0–31.6 ms |
| Corretto 21.0.9, sleep with explicit GC disabled | 86.0–86.6 ms | 0.0 ms |
| Corretto 25.0.5.1, sleep and full collection | 216.2–222.5 ms | 28.9–34.2 ms |
| Corretto 25.0.5.1, sleep with explicit GC disabled | 86.8–88.4 ms | 0.0 ms |

The probe includes a frame-end Unix timestamp in milliseconds on each sample. MacBottle reports overlaps greater than one millisecond and merges overlapping intervals before summing. It retains the first 8,192 pauses longer than one millisecond for this comparison. If the cap is reached, the slowest frame must end before the first omitted pause for the comparison to be available. The run summary counts every recognized pause, regardless of duration. An allocating OpenGL probe also produced valid pause summaries with G1 and generational ZGC. [HotSpot unified logging](https://docs.oracle.com/en/java/javase/21/docs/specs/man/java.html#enable-logging-with-the-jvm-unified-logging-framework)

Seven interleaved runs per setting of `RenderAllocationProbe` through MacBottle on Corretto 21 compared the diagnostic's overhead. Median JVM CPU time was 342 ms with recording off and 360 ms with it on. Median frame-loop P99 was 9.36 ms in both cases. Individual paired CPU results varied. The feature is off by default.

### Collector and JDK follow-up

Each configuration ran five fresh processes per workload in interleaved order. The allocation probe rows give the median result per configuration. The Mario replay used the same 13,960 ticks each time with rendering disabled. Peak RSS comes from `/usr/bin/time -l`.

| JVM | Allocation probe CPU | Allocation probe maximum iteration, median | Mario replay CPU | Mario replay peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Corretto 21.0.9, G1 | 212 ms | 4.687 ms | 468 ms | 161 MiB |
| Corretto 21.0.9, G1 periodic | 217 ms | 4.523 ms | 453 ms | 157 MiB |
| Corretto 21.0.9, generational ZGC with a 768 MiB soft target and 5 s uncommit delay | 95 ms | 0.111 ms | 499 ms | 375 MiB |
| Corretto 25.0.5.1, G1 | 199 ms | 4.060 ms | 434 ms | 166 MiB |
| Corretto 25.0.5.1, G1 with compact object headers | 202 ms | 4.534 ms | 428 ms | 166 MiB |

Generational ZGC reduced CPU time and the longest allocation iteration on the allocation probe, while the Mario replay used more memory and CPU. Compact headers made little difference to peak memory in the Mario replay. The mixed results support selecting a collector or JDK for a measured game and scene. [Java 25 release notes](https://www.oracle.com/java/technologies/javase/25all-relnotes.html)

### Startup with archived Java classes

Build the LWJGL probe as described above and use `--startup` to stop after its first verified frame. The benchmark measures elapsed time from starting each Java process to receiving the `firstFrame=ok` line. It compares the JDK's default startup to using an application archive in 12 fresh processes per configuration, interleaved on an M4 Pro. Dependencies and the extracted LWJGL native libraries were already available.

| Runtime | Default median to first frame | Median with application archive | First recording run to exit | Archive size |
| --- | ---: | ---: | ---: | ---: |
| Corretto 21.0.9, AppCDS | 408 ms | 323 ms | 570 ms | 3.4 MiB |
| Corretto 25.0.5.1, AOT | 308 ms | 254 ms | 1,053 ms | 15.4 MiB |

```sh
java -Xms64M -XstartOnFirstThread -jar FrameWindowProbe.jar --startup
java -Xms64M -XstartOnFirstThread -XX:ArchiveClassesAtExit=probe.jsa -jar FrameWindowProbe.jar --startup
java -Xms64M -XstartOnFirstThread -Xshare:auto -XX:SharedArchiveFile=probe.jsa -jar FrameWindowProbe.jar --startup
java -Xms64M -XstartOnFirstThread -XX:AOTCacheOutput=probe.aot -jar FrameWindowProbe.jar --startup
java -Xms64M -XstartOnFirstThread -XX:AOTMode=auto -XX:AOTCache=probe.aot -jar FrameWindowProbe.jar --startup
```

Use Java 25 for the two AOT commands. For a functional check, add `-Xlog:class+load=info` before `-jar` and look for `FrameWindowProbe` loaded from the shared archive. MacBottle writes archives only for the native JVM it starts. A launcher that spawns a separate game JVM may cache only its own classes. [Java 21 AppCDS](https://docs.oracle.com/en/java/javase/21/docs/specs/man/java.html#creating-a-dynamic-cds-archive-file-with--xxarchiveclassesatexit) · [Java 25 AOT cache](https://docs.oracle.com/en/java/javase/25/docs/specs/man/java.html#ahead-of-time-cache)

### G1 garbage collection workers during play

`RenderAllocationProbe.java` uses LWJGL to draw into a 640 × 360 window. It retains 96 MiB of scene data and allocates 1 MiB of heap buffers per frame. It verifies rendered pixels periodically and checksums the scene and buffer reads. After 120 warm-up iterations it times 480 more. The render-loop P99 includes the software wait that budgets each iteration at roughly 8.3 ms. The work P99 covers allocation, drawing, buffer swaps and event handling through the point before that wait. These are application timings.

Five fresh processes ran each configuration in rotated order on an M4 Pro with macOS 26.6.2. CPU time and frame intervals exclude warm-up. Peak RSS covers the entire process. Every run completed 480 measured iterations with checksum 6,784.

| Corretto and G1 configuration | Render loop CPU | Peak RSS | Loop P99 | Work P99 |
| --- | ---: | ---: | ---: | ---: |
| 21.0.9, automatic worker counts | 374 ms | 531 MiB | 9.35 ms | 3.86 ms |
| 21.0.9, 4 parallel and 1 concurrent | 303 ms | 487 MiB | 9.36 ms | 3.76 ms |
| 21.0.9, 6 parallel | 419 ms | 502 MiB | 9.35 ms | 5.14 ms |
| 25.0.5.1, automatic worker counts | 357 ms | 464 MiB | 9.36 ms | 3.91 ms |
| 25.0.5.1, 4 parallel and 1 concurrent | 306 ms | 452 MiB | 9.35 ms | 3.53 ms |

On Corretto 21 the 4-worker setting also lowered the median CPU time of `JvmFrameProbe` from 218 to 155 ms across seven runs. The headless Mario replay took 458 ms of CPU with automatic worker counts and 463 ms with the limit. MacBottle exposes the limit per game in its native Java settings. [HotSpot garbage collection options](https://docs.oracle.com/en/java/javase/21/docs/specs/man/java.html#advanced-garbage-collection-options-for-java)

Four fresh processes per setting also ran the same Mario level with the framework's own AWT renderer and its 60 FPS target. Each completed 349 game ticks. On Java 21 the worker limit lowered median peak RSS from 189 to 178 MiB and raised CPU time from 1,494 to 1,523 ms. On Java 25 peak RSS went from 199 to 190 MiB and CPU time went from 1,317 to 1,388 ms. To reproduce, use the existing Mario compilation steps, make the framework's `img/` directory available in the working directory, and pass `--rendered` after the level path.

Use the LWJGL dependencies and manifest procedure in [Native Java graphics and slow frames](#native-java-graphics-and-slow-frames), replacing `FrameWindowProbe` with `RenderAllocationProbe` in the source, main class and JAR commands. Run the same JAR on each JDK.

```sh
/usr/bin/time -l java -Xms64M -XX:+UseG1GC -XstartOnFirstThread -jar RenderAllocationProbe.jar
/usr/bin/time -l java -Xms64M -XX:+UseG1GC -XX:ParallelGCThreads=4 -XX:ConcGCThreads=1 \
  -XstartOnFirstThread -jar RenderAllocationProbe.jar
```

### Metal frame timings for Windows games

Record the rendering process with the Instruments **Game Performance Overview** template. In MacBottle, open the finished run, choose **Import Metal frame timings** from its detail menu, and select the `.trace` package. When the rendering PID differs from MacBottle's launch PID, select the layer and process in the import dialog. Exported XML can also be imported on a Mac without Xcode.

```sh
xcrun xctrace export --input recording.trace \
  --xpath "/trace-toc/run/data/table[@schema='metal-perf-overview-layer-per-frame-interval-metric']" \
  --output frames.xml
MacBottleCmd metal-frames recording.trace
MacBottleCmd metal-frames frames.xml
```

MacBottle summarizes each process and layer using the Instruments **On Display** drawable duration. Offsets are relative to the start of the recording. Time between an application's `Present` calls, GPU execution time and the recorded drawable duration measure different events. [Apple’s Game Performance Overview](https://developer.apple.com/videos/play/wwdc2026/388/)

On an M4 Pro with Wine 11.10 and DXVK 1.10.3-20230507-async, the standard D3D11 probe at a sync interval of one produced 592 drawable records with no duration over 33.3 ms. The variant with two deliberate 85 ms application stalls produced 569 records, three over 33.3 ms, and a longest recorded duration of 66.7 ms. In the same execution, its four-second measurement after warm-up reported two intervals between `Present` calls over 33.3 ms and a maximum of 90.1 ms. Compile both variants with `-DPROBE_SYNC_INTERVAL=1` and add `-DPROBE_INSERT_STALL` for the stall variant.

In a separate prefix, DXMT 0.80 on a patched Wine Staging 11.8 build ran the same stall probe. The 14-second recording reached its time limit and yielded 326 drawable records, with two over 33.3 ms. Its `.trace` and exported XML produced identical summaries. DXMT on the tested Wine 11.10 build created a D3D11 device but could not create a Metal view because the required driver interface was missing. [DXMT runtime requirements](https://github.com/3Shain/dxmt/wiki/Device-System-Runtime-Specifications)

### DXVK shader compilation and pixel validation

`d3d11-shaders.c` compiles HLSL before the measured scene. It then introduces four new pixel shaders per frame for 64 frames, reads back one pixel per draw, and checks the expected RGBA value. The scene includes real D3D11 draw and present calls. It uses sync interval one and a separate staging texture for readback.

In MacBottle on an M4 Pro with Wine 11.10 and DXVK 1.10.3-20230507-async, each row shows medians of four fresh processes. Cold cases used distinct shader seeds. Warm cases reused each matching seed, and the order of warm configurations alternated. Rendering CPU time covers the timed scene. Process CPU time also includes shader creation and the 24-frame warm-up, with the initial HLSL compilation excluded.

| Configuration | P95 interval | Failed pixel checks / 256 | Frames over 33.3 ms / 64 | Rendering CPU time | Process CPU time |
| --- | ---: | ---: | ---: | ---: | ---: |
| Synchronous, cold | 55.65 ms | 0 | 64 | 895 ms | 985 ms |
| Synchronous, warm with DXVK state cache | 9.03 ms | 0 | 0 | 215 ms | 640 ms |
| Synchronous, warm with driver cache and DXVK state cache disabled | 9.80 ms | 0 | 0 | 540 ms | 625 ms |
| Synchronous, warm with DXVK state cache and two compiler threads | 9.03 ms | 0 | 0 | 195 ms | 615 ms |
| Asynchronous, cold | 9.30 ms | 256 | 0 | 820 ms | 910 ms |
| Asynchronous, warm with DXVK state cache | 9.06 ms | 0 | 0 | 235 ms | 665 ms |

The cache let DXVK compile pipeline combinations before their first draw. With both caches warm, the scene moved about 325 ms of CPU work out of the rendering interval. Total process CPU time for the two warm synchronous cases was similar. The packaged async build may leave a draw incomplete while its pipeline compiles. [DXVK-macOS cache documentation](https://github.com/Gcenx/DXVK-macOS/blob/1.10.x/README.md#state-cache) · [Async configuration semantics](https://github.com/Gcenx/DXVK-macOS/blob/1.10.x/dxvk.conf)

```sh
x86_64-w64-mingw32-gcc -O2 -ffreestanding -nostdlib -mwindows -Wl,--entry,entry \
  d3d11-shaders.c -ld3d11 -ld3dcompiler_47 -luser32 -lkernel32 -lmsvcrt -o shader-probe.exe
MacBottleCmd run --by-path "$WINEPREFIX" "$WINEPREFIX/drive_c/probe/shader-probe.exe"
```

Set `MACBOTTLE_PROBE_SEED` in the program environment to an unused unsigned integer for a cold run and reuse it for a warm run. Enable the DXVK backend and choose synchronous or asynchronous compilation in the program details. `DXVK_STATE_CACHE=0` disables DXVK's state cache for the driver-only control. The probe writes `shader-probe.bin` next to its executable. Its eight little-endian 64-bit header fields are the counter frequency, shader creation ticks, process CPU time, rendering CPU time, frame count, draw count, failed pixel checks and frames with a failed check. CPU times use 100 ns units. The remaining 64-bit values are the frame intervals in counter ticks.

### DXVK frame queue depth

`d3d11-frame-queue.c` draws a full-screen triangle into a 960 × 540 windowed swap chain with three buffers. It validates a rendered pixel before recording. After one second of warm-up, it records the elapsed time between successive returns from `Present(1, 0)`. The CPU workload adds a timed busy wait before each draw. The GPU workload changes the iteration count in the pixel shader.

Tested on an M4 Pro with macOS 26.6.2, Wine 11.10 and DXVK 1.10.3-20230507-async with synchronous compilation. Each cell is the median of four fresh processes measured for three seconds, with the queue order rotated between rounds. One mixed-workload launch timed out and was retried in the same test bottle.

| Workload (shader iterations, CPU wait) | Measure | 1 frame | 2 frames | 3 frames | Game default |
| --- | --- | ---: | ---: | ---: | ---: |
| Light (32, 0 ms) | Presents/s | 119.42 | 119.33 | 118.67 | 118.79 |
| | P95 interval (ms) | 10.14 | 10.19 | 10.21 | 10.21 |
| Mixed (640, 6.5 ms) | Presents/s | 117.46 | 116.52 | 117.45 | 117.32 |
| | P95 interval (ms) | 14.02 | 14.13 | 14.11 | 13.94 |
| GPU-heavy (1024, 0 ms) | Presents/s | 82.07 | 85.43 | 82.93 | 87.47 |
| | P95 interval (ms) | 22.18 | 22.58 | 22.50 | 21.61 |

The GPU-heavy probe had about 6.6% higher median throughput at the game default than at one frame. The other two workloads stayed within 1% of the one-frame result. Median process CPU usage within each workload differed by at most 2.7 percentage points across queue choices. New programs inherit the DXVK and application queue settings. Previously saved queue limits are preserved, including the one-frame default for legacy settings without this field. [DXVK-macOS frame latency settings](https://github.com/Gcenx/DXVK-macOS/blob/1.10.x/dxvk.conf) · [Microsoft DXGI frame latency guidance](https://learn.microsoft.com/en-us/windows/uwp/gaming/reduce-latency-with-dxgi-1-3-swap-chains)

Instruments exported 575 `On Display` records from the D3D11 stall probe used as a control. The frame queue probe produced no display records when launched under Instruments or recorded by attaching to Wine. A two-buffer variant also produced an empty table. The table above covers the application's submission loop.

```sh
x86_64-w64-mingw32-gcc -O2 -ffreestanding -nostdlib -mwindows -Wl,--entry,entry \
  d3d11-frame-queue.c -ld3d11 -ld3dcompiler_47 -luser32 -lkernel32 -lmsvcrt -o queue-probe.exe
MacBottleCmd run --by-path "$WINEPREFIX" "$WINEPREFIX/drive_c/probe/queue-probe.exe"
```

Set the DXVK frame queue in the program details and leave the FPS limit unset. Set `MACBOTTLE_PROBE_GPU_ITERATIONS`, `MACBOTTLE_PROBE_CPU_MICROS` and `MACBOTTLE_PROBE_SECONDS` in the program environment. The probe defaults to vsync and writes `queue-probe.bin` next to the executable. The first six little-endian 64-bit fields hold counter frequency, process CPU time in 100 ns units, frame count, shader iterations, CPU wait in microseconds, and sync interval. The remaining fields hold each interval in counter ticks. Divide frame count by the sum of those intervals in seconds to get Presents/s.
