import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
from statistics import median
import re
import shutil
import signal
import subprocess
import time

from gravitymark import summarize
from mullion_gpu import summarize_gpu


GIB = 1 << 30
FAILURES = (b"budget denied", b"budget stopped", b"unsupported split", b"gpu hang", b"device removed",
            b"can't present window", b"unsafe reuse", b"submission discarded", b"gpu fault", b"gpu timeout")
EXE = "a712e4a20dfe45446715810b817c4513c7e22827a00e7c57a65f5483c8789f1c"
FLAGS = "-d3d12 -width 1280 -height 720 -fullscreen 0 -vsync 0 -asteroids 200000 -temporal 1 " \
        "-fps 0 -info 0 -sensors 0 -raytracing 0 -meshlet 0 -benchmark 1 -count 1 -close 1"


def output(*args):
    return subprocess.check_output(args, text=True, timeout=3)


def sample():
    level = int(output("/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"))
    swap = output("/usr/sbin/sysctl", "-n", "vm.swapusage")
    used = float(re.search(r"used\s*=\s*([\d.]+)M", swap)[1])
    stats = output("/usr/bin/vm_stat")
    size = int(re.search(r"page size of (\d+)", stats)[1])
    pages = {k: int(v) for k, v in re.findall(r"^([^:\n]+):\s+(\d+)\.", stats, re.M)}
    available = pages["Pages free"] + min(pages["Pages inactive"], pages["File-backed pages"])
    return dict(pressure=level, swapMiB=used, estimatedAvailableMiB=available * size // (1 << 20),
                compressorMiB=pages["Pages occupied by compressor"] * size // (1 << 20),
                swapouts=pages["Swapouts"])


def guard(current, initial=None):
    starting = initial is None
    if current["pressure"] != 1 or current["estimatedAvailableMiB"] < (12288 if starting else 4096):
        raise RuntimeError("Memory pressure or insufficient headroom")
    if current["swapMiB"] > 2048 or current["compressorMiB"] > 4096:
        raise RuntimeError("Swap or compressor above limit")
    if initial and current["swapouts"] > initial["swapouts"]:
        raise RuntimeError("New swap activity")


def light_guard(current, initial=None):
    if current["pressure"] != 1 or current["estimatedAvailableMiB"] < (8704 if initial is None else 4096):
        raise RuntimeError("Insufficient headroom for the 20k scene")
    if current["compressorMiB"] > 6144 or initial and (
            current["swapouts"] != initial["swapouts"] or current["swapMiB"] > initial["swapMiB"] + 32):
        raise RuntimeError("Swap or compressor growth during the 20k scene")


def wait_ready(check, seconds):
    if not seconds:
        return
    deadline = time.monotonic() + seconds
    first = None
    while True:
        current = sample()
        try:
            check(current)
            if first is None:
                first = current
                start = time.monotonic()
            check(current, first)
            if time.monotonic() - start >= 5:
                return
        except RuntimeError:
            first = None
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Timed out waiting for memory headroom: {current}")
        time.sleep(2)


def preflight(check=guard):
    first = sample()
    print(json.dumps(first), flush=True)
    check(first)
    for _ in range(5):
        time.sleep(1)
        current = sample()
        check(current)
        check(current, first)
    return first


def stop(process, app, prefix, env):
    if process.poll() is None:
        try:
            children = subprocess.run(["/usr/bin/pgrep", "-P", str(process.pid), "."],
                                      capture_output=True, text=True, timeout=2, check=False)
            for value in children.stdout.splitlines():
                if not value.isdecimal() or process.poll() is not None:
                    continue
                child = int(value)
                if child > 1 and os.getpgid(child) == child:
                    os.kill(child, signal.SIGTERM)
        except (OSError, subprocess.TimeoutExpired):
            pass
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    if prefix.is_dir():
        try:
            server = app / "Contents/MacOS/wineserver"
            if (app / "Contents/SharedSupport/wine/lib/wine/aarch64-unix/compatdb.so").is_file():
                server = app.parent / "bin/wineserver"
            subprocess.run([server, "-k"], timeout=5,
                           env=dict(env, WINEPREFIX=str(prefix)), check=False)
        except (OSError, subprocess.TimeoutExpired):
            pass
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def probe_guard(current, initial=None):
    if current["pressure"] != 1 or current["estimatedAvailableMiB"] < (3890 if initial is None else 3072):
        raise RuntimeError("Probe stopped for memory pressure or insufficient headroom")
    if current["compressorMiB"] > 8192 or initial and (
            current["swapouts"] > initial["swapouts"] or current["swapMiB"] > initial["swapMiB"] + 32):
        raise RuntimeError("Probe stopped for swap or compressor growth")


def capture(args, env, folder, app, trial, probe=False, light=False, footprint_limit=None, inspect_output=None):
    check = light_guard if light else guard
    if probe:
        first = sample()
        probe_guard(first)
        for _ in range(4):
            time.sleep(0.5)
            current = sample()
            probe_guard(current)
            probe_guard(current, first)
            if footprint_limit is not None and current["compressorMiB"] > first["compressorMiB"] + 384:
                raise RuntimeError("Compressor growth before game launch")
    else:
        first = preflight(check)
    start = time.monotonic()
    growth_start = None
    log = folder / "bridge.log"
    with log.open("xb") as sink, log.open("rb") as stream, (folder / "memory.jsonl").open("x") as series:
        process = subprocess.Popen(args, env=env, cwd=folder, start_new_session=True,
                                   stdout=sink, stderr=subprocess.STDOUT)
        try:
            pending = b""
            while process.poll() is None:
                current = sample()
                current["timeNs"] = time.clock_gettime_ns(time.CLOCK_MONOTONIC)
                series.write(json.dumps(current) + "\n")
                series.flush()
                (probe_guard if probe else check)(current, first)
                if footprint_limit is not None and shutil.disk_usage(folder).free < GIB:
                    raise RuntimeError("Insufficient disk space during game replay")
                if probe and current["compressorMiB"] > first["compressorMiB"] + 384:
                    growth_start = growth_start or time.monotonic()
                    if time.monotonic() - growth_start >= 3 or current["estimatedAvailableMiB"] < 4096:
                        raise RuntimeError("Sustained compressor growth during probe")
                else:
                    growth_start = None
                pending = pending[-256:] + stream.read()
                if inspect_output is not None:
                    inspect_output(pending)
                if footprint_limit is not None and (
                        stream.tell() > 32 * (1 << 20)
                        or any(int(n) > footprint_limit for n in re.findall(rb"(?:footprint|peakFootprint)=(\d+)", pending))):
                    raise RuntimeError("Probe exceeded process footprint or log limit")
                if light and any(int(n) > 5 * GIB for n in re.findall(rb"(?:footprint|peakFootprint)=(\d+)", pending)):
                    raise RuntimeError("20k scene exceeded 5 GiB process footprint")
                if time.monotonic() - start > (100 if probe else 330) or any(msg in pending.lower() for msg in FAILURES):
                    raise RuntimeError("Timeout or graphics failure")
                time.sleep(0.2 if probe or light else 0.5)
        except BaseException:
            stop(process, app, trial / "prefix", env)
            raise
    text = log.read_text(errors="replace")
    if process.returncode or any(word.decode() in text.lower() for word in FAILURES):
        raise RuntimeError(f"Invalid graphics result or exit {process.returncode} in {folder.name}")
    return text


def probes(cli, app, tests, root, resources=False):
    engine = engine_identity(app)
    root.mkdir(mode=0o700)
    home = root / "home"
    home.mkdir()
    trial = home / "trial"
    env = {k: os.environ[k] for k in ("PATH", "USER", "TMPDIR", "LOGNAME") if k in os.environ}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), LANG="en_US.UTF-8")
    workloads = ("resource-probe",) if resources else ("present", "d3d12_indirect_draw", "measure-mullion-d3d12")
    for name in workloads:
        folder = root / name
        folder.mkdir()
        exe = tests / (name + ".exe")
        args = [cli, "trial", "--engine-app", app, "--workspace", trial, "--backend", "dxmt",
                "--mullion-mode", "v8", "--gpu-trace", "--fex-disk-cache", exe]
        if name not in ("present", "resource-probe"):
            args.extend(["--", "dxil"])
        text = capture(args, env, folder, app, trial, probe=True)
        if "MacBottle trial mullionMode=v8" not in text or "MacBottle Mullion ICB v3 mode=pool" not in text:
            raise RuntimeError("Unconfirmed v8 bridge")
        stats = dict(engine=engine, workload=name, executable=hashlib.sha256(exe.read_bytes()).hexdigest())
        if name in ("present", "resource-probe"):
            if "stage=presented pixel=ff0000ff" not in text:
                raise RuntimeError("Presentation failed")
            if resources:
                frames = re.search(r"^resource frames=240 fps=([0-9.]+)\s*$", text, re.M)
                if not frames or float(frames[1]) <= 0:
                    raise RuntimeError("Incomplete resource workload")
                if re.findall(r"resource verified frame=(\d+) bytes=16777216", text) != ["1", "16"]:
                    raise RuntimeError("Unverified upload or retained buffer")
                stats["presentFPS"] = float(frames[1])
                stats["gpu"] = summarize_gpu(text)
                if "resources" not in stats["gpu"]:
                    raise RuntimeError("Expected a resource trace")
        elif name == "d3d12_indirect_draw":
            if not re.search(r"^passed\s*$", text, re.M):
                raise RuntimeError("Indirect drawing failed")
        else:
            frames = re.findall(r"verified frame=(\d+) sparse=(\d) ms=([\d.]+)", text)
            if [(int(i), int(s)) for i, s, _ in frames] != [(i, i % 2) for i in range(136)]:
                raise RuntimeError("Missing verified frames")
            stats["gpu"] = summarize_gpu(text)
            if not all(stats["gpu"][key] for key in ("managedSubmissions", "chunkObserved", "fusionObserved")):
                raise RuntimeError("Missing evidence of v8 chunking or fusion")
            for sparse, label in enumerate(("dense", "sparse")):
                values = sorted(float(ms) for _, mode, ms in frames[8:] if int(mode) == sparse)
                stats[label] = dict(medianMs=(values[31] + values[32]) / 2, p95Ms=values[60], maxMs=values[63])
        (folder / "stats.json").write_text(json.dumps(stats, indent=2, allow_nan=False))
        print(name, json.dumps(stats), flush=True)


def runtime_evidence(trial, folder, text, backend, api, observed=None):
    route = json.loads((trial / "route.json").read_text())
    observation = observed if observed is not None else json.loads((trial / "observation.json").read_text())
    expected = "DXMT" if backend == "mach9-dxmt" else "Mullion"
    required = {"d3d11.dll" if api == "d3d11" else "d3d12core.dll"}
    required.add("compatdb.so" if backend in ("mach9-dxmt", "mach9-mullion") else "winemetal.so")
    if (route.get("graphics") != expected or route.get("api") not in (None, api)
            or observation.get("mappedBackends") != [expected] or observation.get("translator") != "FEX"
            or type(observation.get("sampledPID")) is not int or observation["sampledPID"] <= 0
            or not required.issubset(observation["modules"])):
        raise RuntimeError("No matching mapped renderer or FEX evidence")
    hashes = re.findall(r"^MacBottle trial components=([a-f0-9]{64})$", text, re.M)
    if len(hashes) != 1:
        raise RuntimeError("Missing or ambiguous component fingerprint")
    shutil.copyfile(trial / "route.json", folder / "route.json")
    (folder / "observation.json").write_text(json.dumps(observation, indent=2))
    return dict(backend=expected, components=hashes[0], pid=observation["sampledPID"])


SERIES_PAIRS = 3


def compare_series(root, mode):
    samples = {}
    keys = ("reportedFPS", "p99Milliseconds", "onePercentLowFPS", "readySeconds")
    if mode == "pacing":
        keys += ("footprintPeakBytes", "metalPeakBytes", "drawableMeanMs", "drawableMaxMs")
    for side in ("control", "candidate"):
        rows = [json.loads((root / f"{side}-{n}" / "stats.json").read_text()) for n in range(2 * SERIES_PAIRS)]
        if len({item["runtime"]["components"] for item in rows}) != 1:
            raise RuntimeError("Engine changed during comparison")
        samples[side] = rows
    control, candidate = samples.values()
    same = control[0]["runtime"]["components"] == candidate[0]["runtime"]["components"]
    if same != (mode == "pacing"):
        raise RuntimeError("Pacing needs one identical build. Engine comparisons need distinct builds.")
    pairs = []
    for n, (left, right) in enumerate(zip(control, candidate)):
        if any(left[k] != right[k] or left[k] != control[0][k]
               for k in ("api", "version", "resolution", "asteroids", "antialiasing")):
            raise RuntimeError("Workload mismatch")
        pixels = subprocess.check_output(["/usr/bin/swift", Path(__file__).with_name("gravitymark-pixels.swift"),
                                          root / f"control-{n}", root / f"candidate-{n}"], timeout=90)
        pairs.append(dict(phase="warm" if n % 2 else "first", index=n, workspace=n // 2, image=json.loads(pixels)[0],
                          candidateMinusControl={k: right[k] - left[k] for k in keys}))
    summary = dict(benchmarkOnly=True, mode=mode, pairs=pairs, frameSource="program")
    for phase in ("first", "warm"):
        summary[phase + "MedianDelta"] = {
            k: median(pair["candidateMinusControl"][k] for pair in pairs if pair["phase"] == phase) for k in keys
        }
    (root / "comparison.json").write_text(json.dumps(summary, indent=2, allow_nan=False))


def run(cli, app, root, name, version, v8=False, light=False, comparison=None, workspace=None):
    home = root / ("home-" + version + (f"-{workspace}" if workspace is not None else ""))
    home.mkdir(exist_ok=True)
    trial = home / "trial"
    folder = root / name
    folder.mkdir()
    exe = root / "game/bin/GravityMark.exe"
    env = {k: os.environ[k] for k in ("PATH", "USER", "TMPDIR", "LOGNAME") if k in os.environ}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), LANG="en_US.UTF-8")
    files = [exe.parent / (name + ext) for ext in (".csv", ".png")]
    if any(f.exists() or f.is_symlink() for f in files):
        raise RuntimeError("Existing output files")
    api = "d3d11" if comparison in ("d3d11", "upstream-d3d11") else "d3d12"
    backend = "mach9-dxmt" if comparison == "d3d11" and version == "control" else "dxmt"
    flags = FLAGS.replace("-d3d12", "-" + api).split()
    if light:
        for key, value in (("-width", "640"), ("-height", "360"), ("-asteroids", "20000")):
            flags[flags.index(key) + 1] = value
    mode = ["--mullion-mode", "v8", "--gpu-trace"] if v8 else ["--mullion-mode", "pool"]
    if comparison and comparison != "pacing":
        mode = []
    if comparison == "pacing" and version == "candidate":
        mode.append("--present-gate")
    args = [cli, "trial", "--engine-app", app, "--workspace", trial, "--backend", backend,
            *mode, "--fex-disk-cache", exe, "--", *flags,
            "-times", files[0].name, "-image", files[1].name]
    text = capture(args, env, folder, app, trial, light=light)
    bridge = "v3" if v8 else version
    if (not comparison or v8) and f"MacBottle Mullion ICB {bridge} mode=pool" not in text:
        raise RuntimeError("Unconfirmed engine or failed run")
    logs = list(home.rglob("GravityMark.log"))
    if len(logs) != 1:
        raise RuntimeError("Missing or ambiguous GravityMark log")
    shutil.copyfile(logs[0], folder / "GravityMark.log")
    for src, dst in zip(files, ("times.csv", "shot.png")):
        src.rename(folder / dst)
    metrics = summarize(folder, api)
    if comparison:
        metrics["runtime"] = runtime_evidence(trial, folder, text, backend, api)
    if v8:
        if "MacBottle trial mullionMode=v8" not in text:
            raise RuntimeError("Missing v8 selection")
        metrics["gpu"] = summarize_gpu(text)
        if not metrics["gpu"]["managedSubmissions"]:
            raise RuntimeError("No managed ICB submissions")
        metrics["engine"] = engine_identity(app)
        if comparison == "pacing":
            waits = metrics["gpu"].get("drawable")
            if not waits or waits["gate"] != (version == "candidate"):
                raise RuntimeError("Missing or inconsistent drawable telemetry")
            metrics.update(drawableMeanMs=waits["meanMs"], drawableMaxMs=waits["maxMs"])
    for key in ("footprint", "metal", "idle", "live", "active", "pinned"):
        peaks = re.findall(r"^MacBottle ICB (?:peak|pool allocations=).*?\b" + key + r"=(\d+)", text, re.M)
        metrics[key + "PeakBytes"] = max(map(int, peaks), default=None)
    if (metrics["version"], metrics["resolution"], metrics["antialiasing"], metrics["asteroids"]) != (
            "1.89", "640x360" if light else "1280x720", "Temporal", 20000 if light else 200000):
        raise RuntimeError("Unexpected workload")
    with (folder / "shot.png").open("rb") as image:
        if image.read(8) != b"\x89PNG\r\n\x1a\n":
            raise RuntimeError("Invalid screenshot")
    if (not comparison or v8) and (not metrics["footprintPeakBytes"] or not metrics["metalPeakBytes"]):
        raise RuntimeError("Missing memory samples")
    (folder / "stats.json").write_text(json.dumps(metrics, indent=2))
    print(name, json.dumps(metrics), flush=True)


def engine_identity(app, paced=False):
    root = app / "Contents/lib/mullion"
    files = ["aarch64-unix/winemetal.so", "aarch64-windows/d3d12core.dll"]
    hashes = [hashlib.sha256((root / path).read_bytes()).hexdigest() for path in files]
    receipt = root / "aarch64-unix/macbottle-icb-chunks-v8.sha256"
    proof = root / "aarch64-unix/macbottle-pacing.sha256"
    if paced and (not proof.is_file() or proof.read_bytes() != receipt.read_bytes()):
        raise ValueError("Expected a matching --chunks-paced build")
    if hashes != receipt.read_text().split():
        raise ValueError("Mismatched v8 engine receipt")
    return dict(zip(files, hashes))


def main():
    parser = argparse.ArgumentParser(description="Preflight only unless --run is specified")
    parser.add_argument("--run", nargs=5, type=Path, metavar=("CLI", "V2_APP", "V3_APP", "GAME_ROOT", "NEW_OUTPUT"))
    parser.add_argument("--compare", choices=("d3d11", "upstream-d3d11", "upstream", "pacing"),
                        help="Mach9 vs MetalSharp, two MetalSharp builds, or one paced v8 build twice")
    parser.add_argument("--v8", action="store_true", help="Compare two instrumented v8 bridges on the same core")
    parser.add_argument("--probes", nargs=4, type=Path, metavar=("CLI", "V8_APP", "TEST_DIR", "NEW_OUTPUT"))
    parser.add_argument("--resources", action="store_true", help="Run resource-probe.exe or compare distinct v8 resource allocators")
    parser.add_argument("--light", action="store_true", help="Use the guarded 640x360 20k asteroid v8 scene")
    parser.add_argument("--wait-ready", type=int, default=0, metavar="SECONDS",
                        help="Wait for stable memory before each run, never retry a stopped workload")
    args = parser.parse_args()
    if args.compare and (not args.run or args.v8 or args.light or args.resources or args.probes):
        parser.error("--compare requires --run without other experiment flags")
    if args.wait_ready < 0:
        parser.error("--wait-ready cannot be negative")
    if args.light and not (args.run and args.v8):
        parser.error("--light requires --v8 --run")
    if args.resources and not (args.probes or (args.run and args.v8)):
        parser.error("--resources requires --probes or --run --v8")
    if args.probes:
        if args.run or args.v8:
            parser.error("Use --probes alone")
        with open(__file__, "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            wait_ready(probe_guard, args.wait_ready)
            probes(*(p.resolve() for p in args.probes), resources=args.resources)
        return
    if not args.run:
        wait_ready(guard, args.wait_ready)
        preflight()
        return
    cli, control, candidate, game, root = [p.resolve() for p in args.run]
    if args.compare == "pacing":
        if control != candidate:
            parser.error("Supply the same --chunks-paced engine twice")
        engine_identity(control, paced=True)
    elif args.compare and control == candidate:
        parser.error("Supply two different engines")
    if args.v8:
        left, right = engine_identity(control), engine_identity(candidate)
        same_core = left["aarch64-windows/d3d12core.dll"] == right["aarch64-windows/d3d12core.dll"]
        if args.resources and same_core:
            raise ValueError("Expected distinct v8 allocator builds")
        if left == right or (not args.resources and not same_core):
            raise ValueError("Expected different v8 bridges with identical d3d12core.dll")
    with open(__file__, "rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        check = light_guard if args.light else guard
        wait_ready(check, args.wait_ready)
        preflight(check)
        exe = game / "bin/GravityMark.exe"
        if game in root.parents or hashlib.sha256(exe.read_bytes()).hexdigest() != EXE:
            raise RuntimeError("Expected a dedicated GravityMark 1.89 installation and separate output")
        if shutil.disk_usage(root.parent).free < 10 * GIB:
            raise RuntimeError("Insufficient disk space")
        root.mkdir(mode=0o700)
        subprocess.run(["/bin/cp", "-cR", game, root / "game"], check=True)
        if args.compare:
            engines = [("control", control), ("candidate", candidate)]
            for n in range(2 * SERIES_PAIRS):
                reverse = (n // 2 + n % 2) % 2
                for role, app in (reversed(engines) if reverse else engines):
                    wait_ready(check, args.wait_ready)
                    run(cli, app, root, f"{role}-{n}", role, v8=args.compare == "pacing",
                        comparison=args.compare, workspace=n // 2)
                    time.sleep(10)
            compare_series(root, args.compare)
            return
        a, b = ("control", "candidate") if args.v8 else ("v2", "v3")
        for name, app in ((a + "-1", control), (b + "-1", candidate), (b + "-2", candidate), (a + "-2", control)):
            if name != a + "-1":
                wait_ready(check, args.wait_ready)
            run(cli, app, root, name, name.split("-")[0], args.v8, args.light)
            time.sleep(10)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        raise SystemExit(f"Stopped without retry: {error}")
