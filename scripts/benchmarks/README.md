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

### Cache controls and frame validation

Run the DXVK 1.x state-cache sequence in a fresh directory. Choose a new seed for a new series. Keep that seed constant across all five runs.

```sh
python3 scripts/benchmarks/bench-dxvk.py --cache-only --seed 731207 \
  --cli .build/dd/Build/Products/Debug/MacBottleCmd --graphics-cc zig \
  --output "$TMPDIR/macbottle-state-731207"
```

The sequence uses cold, warm, warm-repeat, disabled and restored configurations. The runner checks the launch environment, the managed state file's size before and after each run, every measured draw and 24 warm-up draws. Exit 27 indicates a pixel mismatch. A missing report, failed exit, wrong backend or unverified file transition invalidates the sample. The disabled case retains files. The OS and driver remain warm. Each 64-frame probe has just one sample in the slowest 1%, so use this as a correctness and stall probe only. Wall time covers the full command. The log-to-host-process interval excludes earlier preparation and says nothing about first-frame latency.

For ARM64 use one of these options with `MacBottleCmd trial` or `probe-fex.py` for each comparison. Keep the translator and backend fixed.

| Option | Scope | Evidence |
| --- | --- | --- |
| `--fex-disk-cache` | FEX translation | Isolated Windows cache path and observed `.foz` bytes on supported builds |
| `--no-pipeline-replay` | MetalSharp DXVK | Replay disabled independently of shader storage. Compare replay and shader bytes and runtime replay counters |
| `--no-dxvk-cache` | DXVK | Bypass state, shader and replay caches together |
| `--pipeline-cache` | MetalSharp D3DMetal | Opt in to experimental archives. Check the engine's `metalsharp: pipeline cache:` messages and free space |
| `--no-mullion-cache` | Mullion via `--backend dxmt` | Disable Mullion's shader cache independently of Metal's own cache |

The ARM64 probe records aggregate directory sizes for the isolated workspace. An engine may ignore a flag. File growth confirms writes, while reuse needs engine evidence and a controlled timing comparison. [FEX configuration](https://github.com/FEX-Emu/FEX/blob/main/FEXCore/Source/Interface/Config/Config.json.in) · [MetalSharp cache options](https://github.com/metalsharp/MetalSharp-Wine/blob/main/docs/OPTIONS.md) · [Mullion debugging guide](https://github.com/dttdrv/mullion/blob/main/docs/DEBUGGING.md)

### Comparing fixed game scenes

`python3 scripts/benchmarks/game-matrix.py /path/to/index.json series.json > comparison.json` reads the index next to the program's run logs. It never launches a game or writes to rating history. Create one entry per run in a series, with the exact ID from the index and the observed settings for that run. This example is a template for the [standalone Wukong tool](https://store.steampowered.com/app/3132990/Black_Myth_Wukong_Benchmark_Tool/). Replace every empty field and confirm completion and image quality after checking the run. Use at least two distinct conditions.

```json
{
  "variable": "cachePhase",
  "source": "metalTrace",
  "runs": [
    {
      "id": "",
      "completed": false,
      "imageChecked": false,
      "profile": {
        "build": "",
        "scene": "Built-in benchmark",
        "launchMode": "standard",
        "api": "d3d12",
        "resolution": "",
        "preset": "",
        "upscaling": "",
        "rayTracing": "",
        "frameGeneration": "",
        "fpsLimit": "",
        "cachePhase": "cold"
      }
    }
  ]
}
```

Use strings such as `1920x1080`, `off`, `uncapped` and the exact upscaling algorithm and percentage. Include any extra quality settings as additional profile fields. Check the API in the game log. Configuration, cache phase and visual checks are operator observations. The tool compares recorded versions, components, machine, route and settings within groups. It cannot detect an undeclared in-game change. Compare `cachePhase`, `cacheDisabled`, `dxvkAsync` or `frameQueue` separately. Use `program` for explicit game frame times or `metalTrace` for an imported Instruments layer. Unknown Steam exits require a matching PID and manual completion evidence, and stay labeled unknown. Reject incomplete, crashed or visually invalid scenes for frame comparisons and retain them in the original logs for reliability analysis.

Set `variable` to `runtime` to compare Wine builds or renderers. Use the same nonempty scene label in MacBottle, a single cache phase and identical game settings. Include failed runs so their completion and crash counts remain visible. Only confirmed, visually checked completions contribute to timing summaries. The report distinguishes process spawn from the first matched game window. The latter may be a splash screen.

For a game with its own instrumentation, set `source` to `scene` and add `frameIntervalsMS` to each completed run alongside `profile`. Supply at least 100 positive intervals in milliseconds from the same measurement point. These intervals measure game callbacks. Keep them separate from display timing. See the [fixed Powder Toy scenario](powder-scene.lua) and [validation notes](../../docs/RUNTIME_VALIDATION.md).

### ARM64 first launch and RpcSs

Use a fresh output directory and one graphics backend. The startup probe skips the CPU test so that the first graphics launch includes initialization. Mullion, D3DMetal and VKD3D use D3D12. DXVK uses D3D11.

```sh
python3 scripts/benchmarks/probe-fex.py --startup-only --backend dxmt \
  --engine-app /Applications/MetalSharp-Wine.app \
  --cli .build/dd/Build/Products/Debug/MacBottleCmd --graphics-cc zig \
  --output "$TMPDIR/macbottle-rpc-$(uuidgen)"
```

The probe measures elapsed wall time from before starting the CLI. It polls the combined log every 10 ms and records when each marker becomes visible. The `program` marker precedes spawning the Windows process. The `window` marker is printed by the program before window creation. The `presented` marker follows pixel readback and a successful Present call. After Present the probe enumerates the COM running object table and checks that the service manager reports RpcSs running. This last check can itself start a demand-start service, so it runs outside the time-to-Present interval.

A successful fresh launch must include initialization and a successful reuse must skip it. The harness rejects RpcSs start/open errors even when the probe eventually exits normally. With custom Wine debug channels, retain error output. Use the same application build, probe, flags and hardware when comparing two CLI versions.

MacBottle lets Wine initialize on its first registry query and checks the RpcSs ImagePath before marking the prefix ready. Unless Explorer was explicitly configured, the bootstrap process alone defers Explorer. This can log a missing Explorer or desktop window during setup. The program receives the original overrides. Check the program-stage window, COM and pixel results separately from setup messages.

### GravityMark D3D12 control

When the Steam workload is unavailable, a Windows [GravityMark](https://gravitymark.tellusim.com/) run provides a separate D3D12 measurement. Keep its results separate from Steam and game ratings. For the 1.89 rasterization workload, use the following arguments with GravityMark.exe in its bin directory.

```text
-d3d12 -width 1280 -height 720 -fullscreen 0 -vsync 0 -asteroids 200000 -temporal 1 -fps 0 -info 0 -sensors 0 -raytracing 0 -meshlet 0 -benchmark 1 -count 1 -close 1 -times times.csv -image shot.png
```

After each successful exit, save times.csv and shot.png from the working directory and GravityMark.log from the Windows user's .GravityMark directory together. Inspect the scene and the screenshot. Verify Direct3D12, the loaded bridge and the completion marker. Run `python3 scripts/benchmarks/gravitymark.py /path/to/run` for the last session in that log. The script checks the sequential frame IDs, clock deltas, score, duration and FPS. It skips only the initial timestamp with no interval. It uses nearest-rank percentiles and the reciprocal of the mean duration of the slowest 1% of frames, rounded down to whole frames.

CrossOver D3DMetal can share its cache by executable basename across prefixes. The log reports the byte sizes of pipeline_cache.bin and bytecode_cache.bin in the macOS user cache under `d3dm/<executable>/shaders.cache` when available. Multiple GPU subdirectories may contribute. File size alone cannot establish a hit, the active renderer or the contents used by one process. Preserve existing caches when measuring. Record any changes to system load or available disk space.

For repeated measurements of one condition, run `python3 scripts/benchmarks/gravitymark.py run1 --repeat run2`. The output includes the arithmetic mean of each per-run metric. Keep the per-run values to spot reversals. The checker compares the version, API, resolution, antialiasing and asteroid count. Check the remaining flags, executable, renderer, cache state and screenshots separately.

#### D3DMetal read-ahead

Set `MACBOTTLE_D3DM_PREFETCH=1` in program settings to request read-ahead from the existing CrossOver D3DMetal cache during launch. Use `0` for ordinary reuse. The launcher checks up to 128 entries, with an 8 ms soft deadline, an 8 MiB limit per file and a 16 MiB total budget. It prioritizes pipeline and bytecode data. The log entry `readAheadRequestedBytes` counts accepted OS hints. It cannot confirm physical reads or pipeline hits. No extra game launch is needed.

To compare an empty cache, reuse and read-ahead, use a dedicated copy of the executable with a unique basename and keep that basename fixed. Check that its cache does not already exist. After each exit save the run artifacts and inventory the cache files before changing conditions. Use the order empty, reuse, read-ahead, read-ahead, reuse, empty. For the final empty run move only the dedicated test cache while the engine is stopped. This does not reset OS or driver caches.

#### Experimental Mullion ICB bridge

Use an unmodified [MetalSharp-Wine 17.0](https://github.com/metalsharp/MetalSharp-Wine/releases/tag/v17.0) ARM64 bundle and the matching [Mullion source](https://github.com/aaf2tbz/mullion/tree/aaa41972c174813945813c72a7f56af0abf2d8fb) on Apple Silicon. The local build below was tested on macOS 26.6.2 with the macOS 26.2 SDK. Choose a new output directory outside the source bundle.

```bash
export PATH="/path/to/llvm-mingw/bin:$PATH"
bash scripts/benchmarks/build-mullion-allocator.sh /path/to/MetalSharp-Wine.app /path/to/mullion .build/icb-core
bash scripts/benchmarks/build-mullion-icb.sh /path/to/MetalSharp-Wine.app /path/to/mullion .build/icb-v3 .build/icb-core
```

The allocator build uses [llvm-mingw 20260908](https://github.com/mstorsjo/llvm-mingw/releases/tag/20260908), Meson, Ninja, Xcode Metal tools and the Wine development files in the engine. It builds only the ARM64X Windows core and its link dependencies in a source copy, one compilation at a time. The bridge script verifies the original signature and checks the bridge, D3D12 core and source hashes. It can also upgrade the specific MacBottle v1 lab copy identified by the script's bridge hash into a separate directory. It keeps the original library for shader conversion and cache routines. Only the new library is ad hoc signed. The copy no longer has the vendor's bundle signature. Keep the official installation for ordinary launches. The generated SHA-256 pair identifies the local v3 bridge and rebuilt core and detects accidental changes. It cannot authenticate a third-party build.

On Apple Silicon, open an x64 program's settings and choose Mullion · FEX in the ARM64 menu. Use the standard backend, the ICB compatibility fix, or experimental buffer reuse. Select the v3 copy for either ICB option. Existing v2 builds with the pinned original core remain supported. Save the trial only after checking game rendering. Restore the previous Wine engine from the same panel.

For the managed CLI path, use the same program settings and choose the mode explicitly. The standard mode clears both ICB flags. The compat mode enables the pipeline fix alone. The pool mode enables the fix and large-buffer reuse.

```bash
.build/dd/Build/Products/Debug/MacBottleCmd run --by-path \
  --arm64-app .build/icb-v3/MetalSharp-Wine.app --backend dxmt --mullion-mode pool \
  /path/to/bottle /path/to/game.exe
```

The same mode option is available to the standalone `trial` diagnostic. Without an explicit mode, existing program flags `MACBOTTLE_MULLION_ICB=1` and `MACBOTTLE_MULLION_ICB_POOL=1` still request the corresponding mode, subject to the same component checks. MacBottle separates the managed ICB shader cache from standard Mullion. Explicit custom paths remain under caller control.

The bridge retries only the matching compute or fragment ICB rejection, once, outside archive-only lookup. It enables [binary functions for compute](https://developer.apple.com/documentation/metal/mtlcomputepipelinedescriptor/supportaddingbinaryfunctions) or fragment functions on a regular render descriptor. On a mesh descriptor it links a small [binary function](https://developer.apple.com/documentation/metal/mtllinkedfunctions/binaryfunctions) to the fragment stage. Every accepted retry must report indirect command support. Check the log for `MacBottle Mullion ICB recovered` by stage. Any remaining PSO failure, device removal, incomplete frame file or missing scene disqualifies the run.

In v3 pool mode the managed threshold is 65,536 commands, or 32,768 when chunking is enabled. Managed private ICBs bypass the D3D12 device pool after retirement. Up to 16 of these buffers can be tracked at once. Checkout matches device, size, and normalized descriptor. The bridge reserves the larger of 2 GiB and one eighth of physical memory for the system. It considers free pages plus the smaller of inactive and file-backed page counts as an estimate. GPU headroom uses 70% of the [recommended working set](https://developer.apple.com/documentation/metal/mtldevice/recommendedmaxworkingsetsize) or half of RAM, whichever is lower, less current allocations. The smaller of system and GPU headroom controls admission. Preflight estimates 1,024 bytes per command in pool mode and 1,536 with chunking enabled. The bridge checks the actual Metal allocation before admission. These thresholds are experimental and apply only to managed allocations.

The idle budget is the smallest of 1 GiB, one twenty-fourth of RAM and one third of remaining headroom. Idle entries expire on a memory check after one second. Hits trigger checks at 250 ms intervals, misses check before and after creation, and Mullion memory queries also trigger eviction. At warning pressure or worse idle entries are released and new large allocations are refused. The retry decision uses the rounded allocation capacity. A request rounded up to 65,536 slots is already managed and cannot retry with fewer indexed commands. Check for budget denials in logs even on exit 0.

The managed record shows process footprint peak, peak sampled [Metal allocation total](https://developer.apple.com/documentation/metal/mtldevice/currentallocatedsize), managed ICB peak (active plus idle), and peak idle bytes. Chunk logs also report the peak bytes held by Metal 4 command buffers from encoding through feedback, counting each resource once, and the managed allocation limit. These figures overlap. Never add them or multiply cumulative allocation counts by buffer size to estimate resident memory. Older logs may omit measurements.

Run the lifecycle checks without a GPU workload using the same pinned source tree.

```bash
xcrun clang -fblocks -I/path/to/mullion/src/winemetal scripts/benchmarks/check-mullion-icb.m \
  -framework Foundation -framework Metal -o .build/check-mullion-icb
.build/check-mullion-icb
python3 scripts/benchmarks/gravitymark-guard.py
```

The last command only checks memory. An explicit run compares the v2 bridge that reports memory samples against v3 with the same GravityMark 1.89 Windows installation in a local APFS copy. The installation root must contain `bin/GravityMark.exe`. Choose a new output directory outside it. The order is v2, v3, v3, v2 with separate trial prefixes, one cold and one warm run per engine. The v2 and v3 builds differ in both core and bridge. Inspect each log and use the screenshot checks below before drawing conclusions.

```bash
python3 scripts/benchmarks/gravitymark-guard.py --run .build/dd/Build/Products/Debug/MacBottleCmd \
  .build/icb-memory/MetalSharp-Wine.app .build/icb-v3/MetalSharp-Wine.app /path/to/GravityMark .build/guarded-runs
```

For this scene the guard requires normal pressure, at least 12 GiB estimated headroom, at most 2 GiB used swap, at most 4 GiB compressor occupancy and no new swapouts during five seconds. It checks before every launch and stops the series on failure. During a run it polls at about half-second intervals, with a 4 GiB headroom floor. It only targets the child process group and its dedicated Wine prefix. Bursts between samples can still cause stalls. No automatic retries or scheduled launches.

This depends on the pinned Mullion command allocator retiring work before releasing its references and initializing the commands it executes when a buffer is reused. Outside the experimental Metal 4 chunk path, the bridge relies on the engine for GPU retirement. Keep the experiment off for other workloads until those lifetimes, memory use and rendering have been checked. The build script checks the D3D12 core hash as well as the bridge hash.

For a 1280×720 screenshot comparison, run `swift scripts/benchmarks/gravitymark-pixels.swift reference repeat1 repeat2 candidate` using run folders. It excludes the center 320 columns with the score panel, averages each sRGB channel in 40×40 blocks, then reports mean and maximum absolute differences from the reference on a 0–255 scale. Compare against known-good repeats and inspect the images. End screens cannot validate every frame or identify smaller rendering defects.

#### Experimental D3D12 ICB chunking

The default allocator build leaves chunking out. The optional patch targets the pinned Mullion source above and applies after the v3 allocator patch. To run the small CPU model without Wine, an engine build, or a GPU submission, use the following commands from the repository root.

```bash
mkdir -p .build
clang++ -std=c++20 -O1 -Wall -Wextra -Werror scripts/benchmarks/check-mullion-chunks.cpp -o .build/check-icb-chunks
.build/check-icb-chunks
```

For an experimental engine build, append `--chunks-baseline` to the allocator build command above, use a fresh output directory for both stages, and pass the new allocator directory to the bridge build. The path also requires pool mode and `MACBOTTLE_MULLION_ICB_CHUNKS=1` in the Windows program environment. Look for `MacBottle ICB chunked slots=` on first use. The v3 bridge banner alone does not confirm a split. This patch changes the generated render resolver and its private parameter layout, even when the per-program switch is off. Keep this engine separate until tested.

The v8 chunk build keeps the v6 private parameter size of 336 bytes and 32-byte stream records. The allocator build emits `chunks-v8.sha256`. The bridge installer checks it and copies the paired hashes into `macbottle-icb-chunks-v8.sha256`. The base pool receipt stays at v3. Older v2 through v7 chunk builds keep separate managed shader caches. Streaming requires v3 or later. Keep any custom shader cache path distinct for each build. MacBottle checks this receipt before accepting any of these program flags and isolates the experimental shader cache and verification history. The flags require the pool mode and the chunk build. No flags are enabled by default.

| Program variable set to 1 | Effect |
| --- | --- |
| `MACBOTTLE_MULLION_ICB_CHUNKS` | Use up to 32 ordered blocks. Choose 65,536 slots above 3 GiB estimated available RAM, 131,072 at 5 GiB and 262,144 at 9 GiB. The bridge separately checks Metal headroom. |
| `MACBOTTLE_MULLION_ICB_COMPACT` | Within indexed chunks, write a primary command and only the required extras in order. The resolver uses 128 threads per group and falls back to fixed slots if the pipeline cannot support that group size. |
| `MACBOTTLE_MULLION_ICB_STREAM` | Also requires compact mode and a v3 or newer chunk build. Carry the next complete indexed draw on the GPU. Use 32,768 slots through 262,144 draws, then 65,536 through 524,288 draws. |
| `MACBOTTLE_MULLION_ICB_PLAN` | Requires streaming and v6 or newer. Compute ordered block boundaries before filling the ICB. Allow the serial Metal 4 queue to skip confirmed empty tail passes. |
| `MACBOTTLE_MULLION_ICB_ADAPTIVE` | Requires streaming and v7 or newer. Let the GPU choose between streaming and planning on every execution. Leave `MACBOTTLE_MULLION_ICB_PLAN` unset. |
| `MACBOTTLE_MULLION_ICB_FUSE` | Requires v8, streaming and forced planning. Leave adaptive mode off. Pack eligible adjacent indexed calls together and omit zero-index or zero-instance draws from the plan. |
| `MACBOTTLE_MULLION_ICB_BATCH` | Merge adjacent non-indexed draws only if argument ranges are consecutive, signature, buffer, primitive and pass tails match and the previous ICB has enough spare capacity. |

The CPU schedules enough blocks for four slots per indexed draw. With streaming enabled, ordinary indexed calls of 16,385 through 524,288 draws that change no bindings can fill each block up to its actual slot capacity. In v5, 33 GPU records of 24 bytes each carry the next draw, remaining count, three dispatch dimensions and an input limit between passes. The first draw that would overflow remains entirely in the next block. A zero-length block forwards the cursor and clears its execution range. For both ordinary and streaming splits, each later block must reuse the first block’s exact GPU resource ID with a matching descriptor. If this fails, the allocator stops without requesting another ICB. Without these conditions the existing eligibility and memory limits still apply. Check the `stream` field of the chunk log to confirm selection.

For 240,000 draws with one slot per draw, 32,768 slots give eight nonempty blocks out of thirty planned. The 65,536-slot control gives four out of fifteen. Empty blocks still incur dispatch and potentially attachment overhead. Compare total GPU time and live bytes against compact mode at the same capacity before enabling it for a workload.

Look for `indirectGrid=1` and `lookahead=1` in the v5 chunk log. The first block dispatches directly. Each subsequent [indirect dispatch](https://developer.apple.com/documentation/metal/mtl4computecommandencoder/dispatchthreadgroups%28indirectbuffer%3Athreadsperthreadgroup%3A%29) reads three 32-bit dimensions at byte offset 8 in its own record. The preceding block bounds the next grid using the remaining draws, the block capacity and the observed prefix sums, rounded up to groups of 128. Empty trailing blocks run one group to clear the execution range and advance the cursor even on replay. This avoids relying on a zero-width grid. There is no CPU readback. GPU count changes cannot remove already encoded passes.

In v5, the current scan locates the end of the first block and an upper bound on the end of the next. A prefix beyond twice the slot capacity cannot fit in two blocks. If the scan ends earlier, each unexamined draw costs at least one slot. The last completing group reads both atomic results and publishes the next record. Each ordered block reuses the same scan storage after the preceding dispatch clears it. Size this storage for the largest grid plus two 32-bit words. There is no additional ICB.

With `planned=1`, each planning threadgroup reduces four tiles of 128 widths. The last active group scans the tile totals, examining individual draws only where a tile crosses a block boundary. It publishes 32 spans and a summary, including empty rows on every replay. A dispatch barrier precedes the first indirect fill. Each fill uses the absolute tile prefix and a local scan, subtracting the block’s base slot. The v6 plan occupies `33 × 32 + 4 × ceil(maxDraws / 128)` bytes. The v7 build packs two tile sums per word, then stores the exclusive prefix and first tile sum in that word. Its forced plan occupies `33 × 32 + 4 × ceil(maxDraws / 256)` bytes. Both reuse one ICB.

With `adaptive=1`, a 128-thread selector samples one draw per stratum of the current count, except when even four slots per draw would fit. It estimates repeated scans from the mean width. Planning is selected when estimated repeats exceed a quarter of the count plus 512 draws. This heuristic affects scheduling only. Every selected path computes the actual widths again. The GPU writes the [indirect dispatch dimensions](https://developer.apple.com/documentation/metal/mtl4computecommandencoder/dispatchthreadgroups%28indirectbuffer%3Athreadsperthreadgroup%3A%29) into a separate record. Streaming runs one reset group to clear any previous plan prefixes. Planning dispatches one group per 512 active inputs. The first fill also uses the GPU count. Barriers separate selection, reset or planning, and fill.

Adaptive mode reserves `34 × 32 + max(4 × ceil(maxDraws / 256), 4 × (capacity / 128 + 2))` bytes. It does not split submissions or poll completion for pass removal. All scheduled passes remain, with zero execution ranges on empty blocks. The launch log identifies the enabled policy, not the GPU choice. Compare v7 streaming, forced planning and adaptive modes using identical input. Include the extra selector and reset or planning dispatches, barriers and attachment traffic in device timings.

With forced planning on the serial Metal 4 path the queue can submit the first block early once per submission when fewer than 16 of 32 slots are occupied. Before each potentially empty tail pass, the encoder checks the producer’s [commit feedback](https://developer.apple.com/documentation/metal/mtl4commitoptions/addfeedbackhandler%28_%3A%29) once until success. Only then can it read this submission’s shared plan. An unchanged, ordered pass with preserved attachments and no tracked side effects can be omitted. Look for `MacBottle ICB empty pass elided`. The first pass always runs, even at count zero. Late feedback, parallel encoding and unsafe cases retain the passes. Empty fills then dispatch one group and publish a zero execution range. [Indirect execution](https://developer.apple.com/documentation/metal/mtl4rendercommandencoder/executecommands%28buffer%3Aindirectbuffer%3A%29) cannot cancel an existing render encoder. Measure feedback timing, extra submission cost and attachment traffic separately. One-slot workloads can dispatch more groups than v5.

With `fuse=1`, ordinary buffer-only indexed calls can share one plan if the arguments are consecutive in the same buffer, there is no count buffer, and the signature, stride, index view, pipeline, root signature, topology, ordering and open pass remain compatible. The command list updates a count and grid in a separate record while recording. Only new physical blocks are encoded. Check for `MacBottle ICB fused inputs=` to confirm a join. At 32,768 slots the combined limit is 262,144 inputs and at most 32 physical passes. Larger or incompatible calls start their own plans. A shared plan reserves up to 5,696 bytes, including the grid and a 512-byte tile map. An isolated call may reserve unused headroom.

When all live draws fit in one block, up to 128 nonempty tiles of 128 inputs each can be addressed directly. More live tiles or multiple physical blocks use the normal prefix scan and fill. A tile with a nonzero draw outside the original per-block input bound is still processed. GPU count buffers retain independent plans. The queue checks for completed work at tail indices 1, 2 and multiples of 4 until ready. It can miss up to three additional empty passes. No feedback is required to save passes from combining partial blocks during recording.

Fusion happens before the ICB is written. Preserve every boundary that requires refilling the same slots. Metal 4 [suspended render passes](https://developer.apple.com/documentation/metal/mtl4renderencoderoptions) cannot interleave compute work, and a [render barrier](https://developer.apple.com/documentation/metal/mtl4rendercommandencoder) cannot establish completion of the entire ICB. Compare pass counts at equal feedback timing and measure attachment traffic separately on device.

The CPU skips eligible indirect draws only when no viewport and scissor pair can cover a pixel, the shader uses only buffers, and the call has no binding changes or other tracked side effects. Check for `MacBottle ICB empty coverage elided`. The final color store can be omitted if the immediately following pass clears the same private single-sample view in full, subject to the existing store tracking and attachment checks. Check for `MacBottle ICB color store elided`. These messages appear once per process. Preserve intermediate color, depth and stencil contents across blocks.

The compact resolver scans widths within a group and looks back through aggregate and inclusive states. After four unsuccessful reads it recomputes the missing group and attempts to publish its sum atomically. The last completing group clears the state for replay. The group size and polling limit are experimental. The CPU model can run without loading Wine or Metal.

```bash
bash scripts/benchmarks/check-mullion-scan.sh
```

The scan check compiles the actual scan helper as single-lane C++ with simulated atomics. It checks 16-bit and 32-bit address wrap, view bounds, partial counts and three group orders. It also checks whole-draw rollover, replay with a shorter count and the 240,000-draw stream against a sequential reference. It cannot test concurrent GPU communication. The chunk model separately checks ordered command output and blended pixels. The mock pool test compares delayed feedback with and without event reuse and checks cross-queue handoff, unrelated timelines, errors and out-of-order retirement.

A managed ordinary request above the available cap fails the experimental run if it cannot split safely, including explicit passes, predication, active queries, multiview, vertex or index buffer changes and UAV writes. The same applies to pressure warnings, insufficient headroom and more than 32 blocks. An exhausted allocator can cause the game to exit. With chunking enabled, the bridge limits total managed active and idle ICBs in the process to the smaller of 512 MiB and 1/48 of physical memory. New allocations must fit both the remaining allowance and current headroom. The bridge can evict idle entries before refusing an allocation. Actual size can exceed the estimate during creation. Other resources, driver allocations and other processes are outside this limit.

The Metal 4 bridge orders dispatch writes before vertex and fragment reads and those stages before the next dispatch on the same queue. A [render stage barrier](https://developer.apple.com/documentation/metal/mtl4rendercommandencoder) cannot signal completion of an entire ICB. Each command buffer holds a reference until [commit feedback](https://developer.apple.com/documentation/metal/mtl4commitoptions/addfeedbackhandler%28_%3A%29) or cancellation before submission. Failed submissions disqualify their resources from reuse. When the existing GPU wait succeeds, the bridge checks the [shared event](https://developer.apple.com/documentation/metal/mtl4commandqueue/signalevent%28_%3Avalue%3A%29) and sequence number before marking a producer complete. A matching buffer can be borrowed before feedback only after CPU owners release it and all outstanding pins confirm completion on one timeline. Pending pins still hold their references through feedback. Unfinished work on another queue or ambiguous dependencies block handoff.

Before a cross-queue commit, the consumer [waits on the GPU](https://developer.apple.com/documentation/metal/mtl4commandqueue/waitforevent%28_%3Avalue%3A%29) for the highest confirmed value per distinct event. The bridge preserves the engine’s own waits. It adds no CPU wait and never schedules a wait for an unconfirmed value. The log samples early checkouts as `MacBottle ICB event reuses=` and cross-queue waits as `MacBottle ICB event waits=` at powers of two. These events operate at submission boundaries. Passes within a submission still rely on stage ordering.

Verify dynamic counts and overlapping translucent draws in a small offscreen test before larger workloads. Compare complete images against a direct draw reference, including repeated submissions and a shorter final block. Measure live ICB bytes, Metal allocation peaks, render-pass count, GPU duration and tail frame times separately. A lower slot count can cost more attachment loads, stores and command resets.

#### Optional Mullion v8 engine

Use the v8 app from the chunk build above. With MacBottle closed, place a copy at `~/Library/Application Support/app.macbottle.MacBottle/ARM64Engines/mullion-v8/MetalSharp-Wine.app`. Keep the app bundle intact. The local installation is separate from the signed release catalog and the automatic Wine engine selector.

On Apple silicon with macOS 26 or later, Settings shows the experimental engine and its Finder location. For an x64 EXE in file launch mode outside a Steam bottle, choose **Mullion v8 (Experimental)** in the program's **Wine engine** picker. If another ARM64 configuration is pinned, restore Wine first. Selection checks the bridge, core and receipts and saves the component fingerprint without launching anything. The original Wine choice remains available through **Restore previous Wine engine**. The v8 prefix does not inherit the original bottle's installed applications, saves or registry.

The explicit `v8` mode uses FEX, the Mullion backend, ICB pool, chunking, compaction, streaming, forced planning and fusion. It disables adaptive scheduling and separate non-indexed batching for this launch. These overrides stay out of the program's custom environment and prefix initialization. The trial menu and CLI also accept a specific v8 bundle using the Mullion backend and `--mullion-mode v8`. The bridge still reports v3 pool mode. A pool observation by itself cannot establish whether the GPU fused any commands. Check for `MacBottle ICB fused inputs=` in the core log.

#### Native Metal ICB timing probe

Run on an Apple silicon Mac with normal memory pressure. This standalone probe creates one private indexed ICB with inherited bindings and a shared offscreen color target. It requires no Wine prefix or game. The default workload is 15,000 inputs and 2,048 slots. Add `-DMB_FULL_ICB` to the compile command for 240,000 inputs and 32,768 slots.

```bash
mkdir -p .build/benchmarks
nice -n 15 clang++ -std=c++20 -O1 -Wall -Wextra -Werror -fobjc-arc -framework Foundation -framework Metal \
  scripts/benchmarks/measure-mullion-icb.mm -o .build/benchmarks/measure-icb
nice -n 15 .build/benchmarks/measure-icb 32 > .build/benchmarks/metal-icb.csv
```

The probe reuses the planning, selection, scanning and sparse tile helpers from `mullion-icb-scan.hpp`. Its small indexed point shader exercises one or two slots per input. The direct reference uses a CPU-expanded index list. Every timed submission must match the reference image and expected slot count. The image includes a unique pixel per input and overlapping blended points. A failure returns a nonzero exit status. Discard partial CSV output on failure.

Each scene runs four warm-up rounds followed by 1–64 timed rounds with rotating order. `planned` uses twelve separate plans. `adaptive` selects per batch. `compact` uses v8 zero-draw removal with twelve separate plans. `fused` uses the same removal with one shared plan. All modes keep the worst-case render passes, including empty tails. Each sample submits one tracked Metal command buffer. CPU time covers parameter preparation through commit. GPU time is the command buffer end time minus its start time. Completion waits and pixel checks occur outside the CPU timer. Check memory pressure before every sample. The 48 MiB guard checks reported Metal allocations at checkpoints, not total system usage.

These measurements isolate the scheduling kernels. The probe uses a simplified resolver and standard Metal command queue. It does not execute the patched D3D12 command list, Metal 4 queue feedback, Wine, or FEX. GPU times are per synthetic submission and cannot be used as frame times.

#### Windows D3D12 indexed draw probe

Use the pinned Mullion tree and llvm-mingw from the allocator build. Build x64 test programs in an isolated directory with a Windows x64 DXC runtime (`dxcompiler.dll` and `dxil.dll`). The programs use Mullion's test helpers. They need an initialized ARM64/FEX trial prefix with the verified v8 app, the Mullion backend and normal memory pressure.

```bash
tests=/path/to/mullion/tests/d3d12
out=.build/benchmarks/windows-d3d12
mkdir -p "$out"
x86_64-w64-mingw32-clang -O1 -DPROBE_D3D12 scripts/benchmarks/d3d-present.c -o "$out/present.exe" -ld3d12 -ldxgi -luser32
for src in "$tests/d3d12_indirect_draw.cpp" scripts/benchmarks/measure-mullion-d3d12.cpp; do
  x86_64-w64-mingw32-clang++ -std=c++20 -static -O1 -I"$tests" "$src" \
    -o "$out/$(basename "$src" .cpp).exe" -ld3d12 -ld3dcompiler_47 -ldxgi -lpsapi
done
```

Run `present.exe` for swapchain and pixel validation, then `d3d12_indirect_draw.exe dxil` to compare direct, indirect and indexed draws. Run `measure-mullion-d3d12.exe dxil` with the v8 planning flags above, once without FUSE and once with FUSE. A missing compiler (exit 77) is a skip. Check the core's chunk and fusion messages as well as the bridge peaks. A requested flag alone does not establish which path ran.

Each submission issues two adjacent 20,000-command indexed draws and copies a 256 × 256 R32_UINT target back to the CPU. Dense and sparse frames alternate. The latter select every 127th pixel with a rotating offset and mix zero index counts and zero instance counts. Every frame checks all 65,536 pixels including the untouched guard area. Require all 136 frames in order and exit 0. Exclude the first eight frames, leaving 64 samples per scene. The timer covers allocator reset, recording, submission, copy and fence wait. Argument preparation and CPU pixel checks are outside the interval. These serial offscreen times cannot be converted to gameplay FPS.

#### Mullion GPU telemetry and v8 comparisons

Rebuild the bridge with `build-mullion-icb.sh` and the v8 allocator. The new CLI flag
`trial --gpu-trace` sets `MACBOTTLE_MULLION_GPU_TRACE=1` for the program on the
dxmt pool or v8 path. It stays off during prefix creation. Older engines without
the instrumentation cannot produce these measurements.

The bridge aggregates completion feedback into 250 ms windows per process. GPU
durations describe submissions. They can overlap and several can serve a single
frame. Use the program's frame intervals for FPS. A final partial window is
flushed when the library unloads normally, with no device reading. Abrupt exits
can lose the tail. Sampled Metal allocation, process footprint and pool bytes
overlap. Active bytes include pinned resources. Keep the raw log for timestamps
and the allocation high-water marks between samples.

Run the native check on macOS 26 or newer with the check binary built above.
The alternating standard Metal and Metal 4 writes must pass byte verification
and report six timed submissions, three from Metal 4.

```bash
MACBOTTLE_MULLION_GPU_TRACE=1 .build/check-mullion-icb --gpu 2> .build/metal-trace.log
python3 scripts/benchmarks/mullion_gpu.py .build/metal-trace.log
```

For an isolated Windows trial, use a fresh output directory and the three
executables from the preceding section. The guard verifies the v8 receipt,
presentation, indirect drawing, then the alternating 136-frame pixel check.
A reported pool hit alone cannot establish that fusion occurred. Review
`chunkObserved` and `fusionObserved` alongside the core log.

```bash
python3 scripts/benchmarks/gravitymark-guard.py --probes "$cli" "$candidate" "$out" .build/v8-probes
python3 scripts/benchmarks/gravitymark-guard.py --v8 --run "$cli" "$control" "$candidate" "$gravity" .build/v8-series
```

For GravityMark, use two instrumented v8 bridges with the same D3D12 core.
The guard runs control, candidate, candidate, control with separate prefixes.
Compare cold runs separately from warm runs. Each result keeps the full run,
intervals starting at or after five seconds and the same intervals grouped by
scene number. Check screenshots with `gravitymark-pixels.swift`. A stopped
trial has no valid performance result.

For an isolated retirement check, use the pinned Mullion source directory in
`$source`. The check creates a real private indexed ICB, borrows it 40 times,
then submits unrelated Metal fills for about 1.6 seconds. It prints device
allocation bytes and pool counters before explicit cleanup. Exit 7 means the
pool still retained the idle object. Exit 3 indicates allocation was refused.

```bash
xcrun clang -O1 -fblocks -I"$source/src/winemetal" scripts/benchmarks/check-mullion-retirement.m \
  -framework Foundation -framework Metal -o .build/check-mullion-retirement
MACBOTTLE_MULLION_ICB=1 MACBOTTLE_MULLION_ICB_POOL=1 MACBOTTLE_MULLION_ICB_CHUNKS=1 \
  .build/check-mullion-retirement
```

#### Tracing GPU allocations and scene transitions

Rebuild both the allocator with `--chunks-baseline` and the Wine bridge. The v8 allocator
keeps up to 128 MiB of eligible idle textures. Before a standalone buffer or heap
request of at least 64 MiB it retires textures idle for over 250 ms. Reuse still
requires the original format, size, usage, GPU completion and initialization
checks. Placement offsets, heap lengths and live buffer contents are preserved.
The bridge caches successful heap size and alignment queries per thread and GPU,
with 16 entries each for buffers and textures. The cache holds no GPU objects.

Use `--gpu-trace` and run `mullion_gpu.py` on the raw bridge log. Each resource
category reports live allocation bytes, its high water mark and cumulative
creation count. Individual allocations of at least 1 MiB log their IDs, storage,
parent IDs, offsets and texture properties. Matching releases identify when Metal
drops the object. Large committed buffer requests in a rebuilt core are grouped
by D3D12 heap type and flags. Request totals include repeated allocations.

- `resources.atMetalPeak` uses the highest device sample paired with a resource
  snapshot. Only standalone buffers, textures, heaps and scratch count toward
  `directBytes`. Heap children and views may overlap. Mapped or sparse buffers
  have separate accounting. Residual bytes can include mapping and driver costs.
- `resources.observedMetalPeakBytes` also covers device samples from large
  allocation events. Transient allocations can still fall between observations.
- `processPeakBytes` is the kernel's process footprint high water mark at the
  last available reading. `sampledPeaksBytes.footprint` uses periodic samples.
  Metal memory can overlap process memory. Avoid adding them.
- Layout hit and miss counters cover the sampled period. Trace collection itself
  costs time. Compare like-for-like builds with tracing in the same state.

Build the optional x64 probe in a separate test directory. Run each engine with
its own output directory. Use `--resources --v8 --run` for a standard GravityMark
comparison across different allocator cores. The existing `--v8 --run` comparison
still requires identical cores.

```bash
x86_64-w64-mingw32-clang -O2 -DPROBE_D3D12 -DPROBE_RESOURCES scripts/benchmarks/d3d-present.c \
  -o "$out/resource-probe.exe" -ld3d12 -ldxgi -luser32
python3 scripts/benchmarks/gravitymark-guard.py --resources --probes "$cli" "$candidate" "$out" .build/resource-run
```

The probe clears and retires 16 committed 2048×2048 targets, pauses 325 ms,
then creates a 128 MiB heap and a 128 MiB upload buffer. It places textures and
buffers at rotating offsets, copies a region into the swapchain, presents and
waits on a fence for each iteration. Timing covers 240 iterations after 16
warm-ups. The original red pixel readback runs separately. The reported rate
measures this synchronized test loop. Use GravityMark frame intervals or a
game replay for gameplay conclusions.

#### Large D3D12 buffers

Use the same command-list patch in both builds. An indirect draw that cannot
use the streaming path (for example a pipeline with UAV writes) must fit the
regular allocation budget in full for new storage. A compatible indexed UAV
draw of up to 32,768 commands can reuse an existing ICB after headroom drops
below 5 GiB. The bridge still checks the current slot budget on a pool miss.
Only eligible streaming draws use the smaller block size. A command list
reporting an unsupported split is still a failed run.

With GPU tracing enabled, `resources.largeBuffers` links each standalone Metal
allocation of 16 MiB or more to the D3D12 heap type, requested size and flags
when available. A per-allocation key joins the two logs without printing raw
addresses. Compare sizes and usage across runs, since IDs are process-local.
`eventsMs` records the first Map, Unmap, GPU address request, SRV and UAV
requests and the times of application release and queue retirement, relative
to D3D12 creation. These use the Windows tick clock. Metal allocation and
release use the host monotonic clock. Without a release, `observedMs` gives
only the lower bound through the last recorded event.

The bridge records the first 128 encoded blits per direction, then powers of
two. Copy counts are lower bounds and peers are sampled. Texture spans report
the Metal image pitch, which can include padding. An upload heap alone does
not establish that data went to a texture. Check `toTexture` and destination
IDs. For resident geometry or storage, check copy destinations, shader views
and the time those allocations remain live.

The resource probe now copies 16 MiB from the end of the upload buffer into
a default buffer and verifies every byte on iterations 1 and 16, releasing
the upload after the first verification. Use the following command to compare
two allocator builds with the same small scene.

```bash
python3 scripts/benchmarks/gravitymark-guard.py --light --resources --v8 --run \
  "$cli" "$control" "$candidate" "$gravity" .build/gravity-20k
```

The light run checks 640×360, 20,000 asteroids and Temporal AA. It requires
8.5 GiB of estimated available memory at startup and retains a 4 GiB floor.
It stops on new swapouts, abnormal pressure, compressor usage above 6 GiB
or a recorded process footprint over 5 GiB. The standard workload retains
its existing preflight. Compare completed runs with matching screenshots and
frame logs, and keep stopped runs separate.

For a matching control build, pass `--chunks-control` to
`build-mullion-allocator.sh` in a new directory and build the bridge with
that directory. The bridge verifies the control receipt and bypasses layout
caching. Use `--chunks-baseline` for the original v8 build with the smaller texture pool
and layout cache. Use `--chunks-buffers` to additionally test private GPU
buffers and write-combined uploads. All three keep the same buffer trace and
ordered ICB reuse fix, and require v8 at launch.

In the optional `--chunks-buffers` build, eligible committed buffers of 16 MiB or more use write
combining on UPLOAD and private storage on DEFAULT. READBACK, custom heaps,
placed, shared, reserved and externally backed resources retain their original
handling. A persistent mapping remains valid for the entire resource lifetime.
The implementation does not recycle live GPU addresses or clear application
memory based on time since the last observed copy.

Pass `--wait-ready 600` to wait up to ten minutes for stable headroom before a
run. An interrupted benchmark is never retried automatically. The image check compares block averages
outside the score panel. It cannot verify every frame.

```bash
swift scripts/benchmarks/gravitymark-pixels.swift --light reference-directory candidate-directory
```

## Isolated DXMT and Mullion comparisons

Use the MacBottle CLI, a dedicated GravityMark 1.89 directory and a new output
directory for each series. Set `mach9` to the unpacked Mach9 runtime's
`wine.app` and keep the adjacent `bin` and `lib` links intact. Set `metalsharp`
to `MetalSharp-Wine.app`. Mach9 trials target standalone x64 programs under
FEX. They do not migrate an existing Steam bottle.

The Mach9 0.9.0 runtime requires macOS 27. Its `wine.app` contains
`Contents/SharedSupport/wine`. The 0.4.0 archive for macOS 26 uses an
older layout and lacks the Mullion backend required for hybrid trials.
The CLI checks the system version before creating a trial workspace.

```sh
"$cli" trial --engine-app "$mach9" --workspace "$out/dxmt" --backend mach9-dxmt "$gameExe" -- -d3d11
python3 scripts/benchmarks/gravitymark-guard.py --compare d3d11 --run "$cli" "$mach9" "$metalsharp" "$gravity" "$out/d3d11"
```

The Mach9 rule selects DXMT for D3D11. For a D3D12 trial use
`--backend mach9-mullion` and a D3D12 workload. That combination still routes
D3D11 to DXMT. The legacy MetalSharp option `--backend dxmt` selects Mullion.
The D3D11 series compares two complete runtime stacks. Differences in Wine
or FEX can affect the result.

Each series creates three pairs of isolated workspaces. Each pair runs once
on a fresh prefix and once on the same prefix in reverse order. System
caches may persist. Inspect `route.json`, `observation.json` and `stats.json` inside
each run. A missing process, translator or renderer confirmation prevents
a comparison. In `comparison.json`, deltas are candidate minus control.
The final-frame pixel difference is a cue for visual inspection. It cannot
detect transient rendering errors.

### Comparing two Mullion revisions

Use two local Mullion checkouts and two corresponding MetalSharp bundles.
The offline report checks pinned upstream merge commits against each Git
history and compares component hashes separately. A cherry-pick can have a
different commit ID. Review the build provenance before attributing a change
to a particular source revision.

```sh
python3 scripts/benchmarks/mullion-upstream.py "$srcA" "$srcB" --app "$first" --app "$second"
python3 scripts/benchmarks/gravitymark-guard.py --compare upstream-d3d11 --run "$cli" "$first" "$second" "$gravity" "$out/upstream11"
python3 scripts/benchmarks/gravitymark-guard.py --compare upstream --run "$cli" "$first" "$second" "$gravity" "$out/upstream12"
```

### Present pacing experiment

The optional v8 build adapts the [Present fence gate](https://github.com/dttdrv/mullion/pull/688)
and records [drawable acquisition waits](https://github.com/dttdrv/mullion/pull/677).
Use the pinned allocator source and matching MetalSharp bundle required by
the build scripts. Both arms use the same binary. Only the candidate enables
`--present-gate`. The regular v8 build keeps its existing behavior.

```sh
bash scripts/benchmarks/build-mullion-allocator.sh "$metalsharp" "$src" "$out/allocator" --chunks-paced
bash scripts/benchmarks/build-mullion-icb.sh "$metalsharp" "$src" "$out/bridge" "$out/allocator"
paced="$out/bridge/MetalSharp-Wine.app"
python3 scripts/benchmarks/gravitymark-guard.py --compare pacing --run "$cli" "$paced" "$paced" "$gravity" "$out/pacing"
```

Compare frame-time tails, drawable wait times, peak memory and screenshots
together. These experiments do not update game recommendations.

### Mullion v8 P4 and the Windows Quake II replay

Use the same pinned MetalSharp app, source and LLVM-MinGW toolchain as above.
Build each pair in new directories. `--chunks-baseline` preserves the original
v8 behavior. `--chunks` includes P4 and generates an extra receipt binding the
core to the bridge. Other experimental flags keep their existing behavior.

```sh
b=scripts/benchmarks
bash "$b/build-mullion-allocator.sh" "$metalsharp" "$src" "$out/old-core" --chunks-baseline
bash "$b/build-mullion-icb.sh" "$metalsharp" "$src" "$out/old" "$out/old-core"
bash "$b/build-mullion-allocator.sh" "$metalsharp" "$src" "$out/new-core" --chunks
bash "$b/build-mullion-icb.sh" "$metalsharp" "$src" "$out/new" "$out/new-core"
```

For the per-program picker, keep the new bundle at
`~/Library/Application Support/app.macbottle.MacBottle/ARM64Engines/mullion-v8-p4/MetalSharp-Wine.app`.
The original v8 location and prefix remain separate. Neither build is an automatic recommendation.

Run the native checks on an Apple Silicon Mac. The layout workload deliberately
alternates descriptors mapping to the same cache slot. Its CPU time only measures
layout queries. The command pool test uses simulated resources and includes
expected budget denials.

```sh
xcrun clang++ -std=c++20 -O2 "$b/check-mullion-p4.cpp" -o "$out/core-check"
"$out/core-check"
xcrun clang -O2 -fblocks -DMB_P4=1 -I"$src/src/winemetal" "$b/check-mullion-icb.m" -framework Foundation -framework Metal -o "$out/icb-check"
"$out/icb-check"
for mode in A B; do
  flags=()
  if test "$mode" = B; then flags+=("-DMB_P4=1"); fi
  xcrun clang -O2 -fblocks "${flags[@]}" -I"$src/src/winemetal" "$b/check-mullion-layout.m" -framework Metal -framework Foundation -o "$out/layout$mode"
done
for mode in A B B A B A A B; do printf '%s ' "$mode"; "$out/layout$mode"; done
```

The replay uses [MrQuake2](https://github.com/glampert/mr-quake2/tree/3fa1615edea11bfb04358c3375e381bc5c3c4d64)
and the [Quake II demo data](https://github.com/yquake2/yquake2remaster/blob/master/doc/020_installation.md).
Use the demo's `Install/Data/baseq2/pak0.pak` and a local x64
`d3dcompiler_47.dll`. The build script verifies the demo hash and fetches the
pinned engine source with `gh`. It builds in a new folder with LLVM-MinGW,
disables Optick and PIX, records the game's timedemo clock and QPC intervals,
and optionally reads back the 250th rendered view. Keep third-party binaries
and game files outside version control.

```sh
python3 "$b/build-mrquake2.py" "$pak" "$compiler" "$out/mrq2"
python3 "$b/quake2.py" "$cli" "$out/old/MetalSharp-Wine.app" "$out/new/MetalSharp-Wine.app" "$out/mrq2/bin" "$out/quake2-results" --wait 120
```

The runner isolates each engine's home and Wine prefix, reuses the same game
path and resets the game files for each run. It checks both images before the
timed A/B/B/A runs. Each timed run uses the same demo at 1280×720 with GPU
telemetry, sound off and no readback. The runner checks FEX, mapped modules,
GPU samples, completion, frame counts and both clocks. It keeps the small
probe memory limits and stops on a reported footprint above 1536 MiB.
`--wait` limits the time to wait for headroom before each launch. A failed run
leaves its logs in place. Only complete comparisons write `comparison.json`.
A short timedemo measures game-loop throughput and frame pacing, not display
refresh rate or long-session stability.

For Quake II, `preflight.jsonl` records free disk space and memory samples for
each stage, even if a launch is blocked. The runner requires at least 2 GiB
free before a launch and stops if available space drops below 1 GiB during the
run. The `monitoring` section of a completed report counts intervals and
stalls longer than 100 ms across both timed runs per engine and retains the
worst interval. The image checks are excluded. An interrupted or rejected run
does not count as a completed test or as a game crash.

### Testing D3D12 upload buffer reuse

`--chunks-uploads` builds a separate P4 candidate. Keep it outside the engine
picker during evaluation. It reuses idle, exclusively owned, committed upload
buffers on the same device after queued work retires. Matching requires the
same size, in 64 KiB steps from 64 KiB to 2 MiB. The pool holds at most eight
buffers and 8 MiB. It clears bytes before reuse, ages entries at 250 ms on
maintenance calls, and drains on pressure. Set `MACBOTTLE_MULLION_UPLOAD_POOL=0`
in the engine environment to disable reuse in this build.

```sh
b=scripts/benchmarks
bash "$b/build-mullion-allocator.sh" "$metalsharp" "$src" "$out/upload-core" --chunks-uploads
bash "$b/build-mullion-icb.sh" "$metalsharp" "$src" "$out/uploads" "$out/upload-core"
xcrun clang++ -std=c++20 -O2 -Wall -Wextra -Werror "$b/check-mullion-uploads.cpp" -o "$out/check-pool"
"$out/check-pool"
x86_64-w64-mingw32-clang -O2 "$b/check-mullion-upload.c" -o "$out/check-upload.exe" -ld3d12 -ldxguid
python3 "$b/quake2.py" "$cli" "$out/old/MetalSharp-Wine.app" "$out/new/MetalSharp-Wine.app" "$out/mrq2/bin" "$out/three-way" --third "$out/uploads/MetalSharp-Wine.app" --upload-probe "$out/check-upload.exe" --cycles 3 --wait 180
```

The optional Windows probe runs on the last two engines before collecting
timings. It checks the initial contents and live GPU addresses,
then verifies every byte after each of 64 GPU copies and fence signals.
Compare actual 1 MiB Metal allocation counts in the traces as well.

With three engines the first cycle runs A B C C B A. Each subsequent cycle
rotates the starting engine and reverses the second pass. Three cycles put
each engine in each position twice. The first image run per engine checks
the back buffer separately. A short wait **after** the timedemo lets the
runner verify the core, bridge and FEX mappings of the actual Metal process.
The report counts physical 1 MiB buffers across the process, including
startup. The count measures allocator activity. It cannot establish a memory
or frame-rate improvement on its own. Compare timing distributions, peak
footprint, sampled Metal memory, slow frames and failed launches together.

### Second-round shader and frame-time diagnostics

To test the second candidate, build the third engine with `--chunks-tuned`
in fresh output directories. Use the same original v8 and P4 builds for A
and B. Rebuild MrQuake2 once for all three engines with the current build
script. The image run warms each engine's own caches. Keep its measurements
separate from the six timing runs per engine.

The third build combines upload reuse with a per-device ring holding the
last 16 newly loaded shader functions. Each retained payload is at most
256 KiB. The 4 MiB payload limit excludes driver allocations and references
still owned by active pipelines. The engine drops these extra references
under memory pressure. It honors disabled shader caching and Metal capture.
`MACBOTTLE_MULLION_SHADER_RETAIN=0` disables retention. No draw is skipped.

With GPU tracing, the device emits counters when it shuts down. `shaders`
counts requests, `builds` includes loading stored functions and `translations`
counts compiler calls. `eligible`, `retained` and `reused` refer to upload
buffers. `busy` indicates a failed ownership or backing check, and `pressure`
counts releases excluded by the memory governor. An absent record means the
counters are unknown.

The instrumented renderer collects QPC ticks in memory. After timing ends,
`phases.csv` records elapsed ticks and call counts as `ticks/calls`. Row 0
covers startup. Row 37 covers the interval between the 37th and 38th
timestamps. The last row has no subsequent timestamp and is excluded from
the totals. The QPC frequency is in the third field of `frames.csv`'s
header. Allocation time can overlap upload time. Fence waits usually fall
inside frame advance. A screenshot also forces a separate wait. Closing
the command list may wait on deferred pipeline
work. A long API call alone cannot identify the thread or GPU event it
waited for.

`focus.txt` stores one window state per timestamp. F means foreground,
B means background and M means minimized. Inspect `comparableFocus` before
interpreting the medians. If it is false, compare only complete groups
with the same stable foreground or background state across all engines.
`pairedTimings` groups complete passes by window state and lists each
included run. It reports medians of per-run measurements, CPU phase totals
and the number of passes where the last engine beat each other engine on
FPS or 1% low. Mixed or minimized passes and image checks are excluded.

### Third-round D3D12 queue synchronization

Build the third engine in a new directory with `--chunks-sync`. This
includes the second-round caches. Direct queue submission and encoding
workers request rendering QoS when the engine's QoS policy allows it.
The completion thread skips the feedback-count query when its pending
list is empty and no blocking check is requested.

During an ordinary GPU warning timer, a change of sequence updates the
current buffer and start time under the same lock. The monitor rechecks
both at its deadline. Explicit device timeouts and GPU debug tracing keep
the per-transition notifications. Shutdown always wakes the monitor.
The order of GPU completion, CPU callbacks and fence signaling is unchanged.
`MACBOTTLE_MULLION_QUEUE_SYNC=0` or Metal capture disables these optimizations.

Run both the original timeout tests and delayed wakeup checks against
the patched source in the allocator output directory.

```sh
for test in "$core/source/tests/host/queue_watch.cpp" "$b/check-mullion-sync.cpp"; do
  xcrun clang++ -std=c++20 -Wall -Wextra -Werror -O2 -I"$core/source/src/d3d12" "$test" -o "$core/check-watch"
  "$core/check-watch"
done
```

When GPU tracing is on, `queues` contains per-type totals for the process
in nanoseconds. The `execute` stage measures queue-side encoding and
submission. The `present` stage includes `acquire` for drawable acquisition.
The `gpu` stage measures the time the completion thread spends in the
Metal wait path. These stages can overlap. `watchNotifies` counts calls to
notify the diagnostic thread, which can already be awake. Use the renderer's
per-interval `wait` field for the time the game spends waiting on its fence.
