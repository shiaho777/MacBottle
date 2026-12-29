import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
from statistics import median
import subprocess
import time

from gravitymark import frame_stats
from mullion_gpu import summarize_gpu


PAK = "cae257182f34d3913f3d663e1d7cf865d668feda6af393d4ecf3e9e408b48d09"
FLAGS = ("-d3d12 +set basedir . +set vid_ref D3D12 +set vid_mode -1 +set vid_width 1280 +set vid_height 720 +set vid_fullscreen 0 "
         "+set s_initsound 0 +set in_mouse 0 +set timedemo 1 +demomap q2demo1.dm2")
GUARD = Path(__file__).with_name("gravitymark-guard.py")
checks = runpy.run_path(str(GUARD))
MAX_FOOTPRINT = 1536 << 20


def preflight(output, name, wait):
    with (output / "preflight.jsonl").open("a") as log:
        def check(state, initial=None):
            if initial is None:
                free = shutil.disk_usage(output).free >> 20
                row = dict(name=name, timeNs=time.monotonic_ns(), diskMiB=free, **state)
                print(json.dumps(row), file=log, flush=True)
                if free < 2048:
                    raise RuntimeError("Insufficient disk space for isolated prefixes")
            checks["probe_guard"](state, initial)

        if wait:
            checks["wait_ready"](check, wait)
        else:
            check(checks["sample"]())


def digest(path):
    with path.open("rb") as stream:
        value = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            value.update(chunk)
        return value.hexdigest()


def intervals(path):
    rows = path.read_text().splitlines()
    frames, elapsed, frequency, samples = map(int, rows[0].split(","))
    if not (600 <= frames <= 640 and frames == samples == len(rows) and elapsed > 0 and frequency > 0):
        raise ValueError("Incomplete q2demo1 timedemo")
    values = [int(n) * 1000 / frequency for n in rows[1:]]
    if min(values) <= 0 or abs(sum(values) - elapsed) > max(100, elapsed * .05):
        raise ValueError("Inconsistent timedemo clocks")
    return dict(gameFPS=1000 * frames / elapsed, **frame_stats(values))


def phase_stats(path, clock):
    lines = path.read_text().splitlines()
    fields = ("shader", "pipeline", "upload", "allocation", "flush", "retire",
              "close", "submit", "present", "advance", "wait")
    times = clock.read_text().splitlines()
    frames, _, frequency, _ = map(int, times[0].split(","))
    if (not lines or lines[0] != "interval," + ",".join(fields) or len(lines) != frames + 2
            or len(times) != frames or frequency <= 0):
        raise ValueError("Invalid phase trace header or length")
    rows = []
    calls = dict.fromkeys(fields, 0)
    for index, line in enumerate(lines[1:]):
        values = line.split(",")
        if int(values[0]) != index or len(values) != len(fields) + 1:
            raise ValueError("Invalid phase sequence")
        durations, counts = {}, {}
        for key, value in zip(fields, values[1:]):
            ticks, count = map(int, value.split("/"))
            if ticks < 0 or count < 0 or (not count and ticks):
                raise ValueError("Invalid phase counter")
            durations[key] = ticks * 1000 / frequency
            counts[key] = count
        if not index:
            startup = counts
            continue
        if index == frames:
            break
        elapsed = int(times[index]) * 1000 / frequency
        outer = sum(value for key, value in durations.items() if key not in ("allocation", "wait"))
        if max(durations.values()) > elapsed + .01:
            raise ValueError("Phase exceeds frame interval")
        for key, count in counts.items():
            calls[key] += count
        rows.append(dict(index=index, elapsedMs=elapsed, phasesMs=durations,
                         outsideMeasuredMs=max(0, elapsed - outer), calls=counts))
    if not rows or not calls["present"]:
        raise ValueError("No presented frames in phase trace")
    return dict(startupCalls=startup, calls=calls, totalsMs={
        key: sum(row["phasesMs"][key] for row in rows) for key in fields
    }, slowest=sorted(rows, key=lambda row: -row["elapsedMs"])[:max(1, len(rows) // 100)])


def engine_counters(text):
    counters = re.findall(r"MacBottle D3D12 shaders=(\d+) builds=(\d+) translations=(\d+) eligible=(\d+) "
                          r"reused=(\d+) retained=(\d+) busy=(\d+) pressure=(\d+)", text)
    if not counters:
        return {}
    if len(counters) != 1:
        raise ValueError("Ambiguous device counters")
    names = ("shaders", "builds", "translations", "eligible", "reused", "retained", "busy", "pressure")
    row = dict(zip(names, map(int, counters[0])))
    if not (row["translations"] <= row["builds"] <= row["shaders"]
            and row["reused"] <= row["retained"] <= row["eligible"]):
        raise ValueError("Invalid device counters")
    return row


def queue_timings(text):
    records = re.findall(r"MacBottle queue type=(\d+) sync=([01]) stage=(execute|acquire|present|gpu) "
                         r"calls=(\d+) ns=(\d+) peak=(\d+) watchNotifies=(\d+)", text)
    queues = {}
    for kind, enabled, stage, count, ns, peak, notices in records:
        key = int(kind), bool(int(enabled))
        queue = queues.setdefault(key, dict(type=key[0], sync=key[1], watchNotifies=0, stages={}))
        calls, total, longest = map(int, (count, ns, peak))
        if longest > total or (not calls and total):
            raise ValueError("Invalid command queue timing")
        if stage == "gpu":
            queue["watchNotifies"] += int(notices)
        row = queue["stages"].setdefault(stage, dict(calls=0, ns=0, peakNs=0))
        row["calls"] += calls
        row["ns"] += total
        row["peakNs"] = max(row["peakNs"], longest)
    if any(len(queue["stages"]) != 4 for queue in queues.values()):
        raise ValueError("Incomplete command queue timing")
    return list(queues.values())


def sequence(keys, cycles):
    keys = tuple(keys)
    if cycles < 1 or keys not in (("A", "B"), ("A", "B", "C")):
        raise ValueError("Expected two or three engines and a positive cycle count")
    for key in keys:
        yield key + "-image"
    for cycle in range(cycles):
        offset = cycle % len(keys)
        order = keys[offset:] + keys[:offset]
        for index, group in enumerate((order, reversed(order)), 1):
            for key in group:
                yield key + str(2 * cycle + index)


def buffers(text, pid):
    live = set()
    peak = created = 0
    for line in text.splitlines():
        if line.startswith(f"MacBottle alloc pid={pid} ") and " kind=buffer bytes=1048576 " in line:
            number = int(re.search(r" id=(\d+) ", line)[1])
            if number in live:
                raise ValueError("Duplicate live buffer")
            live.add(number)
            created += 1
            peak = max(peak, len(live))
        elif line.startswith(f"MacBottle release pid={pid} "):
            live.discard(int(re.search(r" id=(\d+)\b", line)[1]))
    if not created:
        raise ValueError("Missing 1 MiB allocation trace")
    return dict(buffer1MiBAllocations=created, buffer1MiBPeakLive=peak, buffer1MiBLastLive=len(live))


def paired_timings(rows, keys):
    matched = {}
    for focus in ("foreground", "background"):
        groups = []
        for offset in range(0, len(rows), len(keys)):
            group = rows[offset:offset + len(keys)]
            if len(group) == len(keys) and all(r.get("focus") == focus for r in group):
                groups.append({r["name"][0]: r for r in group})
        if not groups:
            continue
        fields = ("gameFPS", "onePercentLowFPS", "p99Milliseconds", "footprintPeakBytes",
                  "metalPeakBytes", "buffer1MiBAllocations")
        medians = {k: {f: median(g[k][f] for g in groups) for f in fields} for k in keys}
        phases = {}
        if all("phases" in row for group in groups for row in group.values()):
            phases = {k: {f: median(g[k]["phases"]["totalsMs"][f] for g in groups)
                          for f in groups[0][k]["phases"]["totalsMs"]} for k in keys}
        candidate = keys[-1]
        wins = {k: {f: sum(g[candidate][f] > g[k][f] for g in groups)
                    for f in ("gameFPS", "onePercentLowFPS")} for k in keys[:-1]}
        matched[focus] = dict(runs=[[g[k]["name"] for k in keys] for g in groups],
                              medians=medians, medianPhaseTotalsMs=phases, candidateWins=wins)
    return matched


def summarize(rows, keys=("A", "B"), cycles=1):
    if [r["name"] for r in rows] != list(sequence(keys, cycles)):
        raise ValueError("Incomplete or reordered timed series")
    if len({r["sampleCount"] for r in rows}) != 1 or len({r["image"] for r in rows[:len(keys)]}) != 1:
        raise ValueError("Frame count or back buffer mismatch")
    fields = ("gameFPS", "onePercentLowFPS", "p95Milliseconds", "p99Milliseconds", "over100ms",
              "footprintPeakBytes", "metalPeakBytes", "buffer1MiBAllocations", "buffer1MiBPeakLive")
    medians, monitoring = {}, {}
    for key in keys:
        if len({r["runtime"]["components"] for r in rows if r["name"][0] == key}) != 1:
            raise ValueError("Inconsistent runtime components")
        measured = [row for row in rows[len(keys):] if row["name"][0] == key]
        medians[key] = {field: median(row[field] for row in measured) for field in fields}
        monitoring[key] = dict(completedRuns=len(measured),
                               intervals=sum(row["sampleCount"] for row in measured),
                               over100ms=sum(row["over100ms"] for row in measured),
                               over60FPSBudget=sum(row["over60FPSBudget"] for row in measured),
                               minFPS=min(row["gameFPS"] for row in measured),
                               maxFPS=max(row["gameFPS"] for row in measured),
                               worstMilliseconds=max(row["maxMilliseconds"] for row in measured))
    states = {row.get("focus", "unknown") for row in rows[len(keys):]}
    return dict(medians=medians, monitoring=monitoring, focusStates=sorted(states),
                pairedTimings=paired_timings(rows[len(keys):], keys),
                comparableFocus=len(states) == 1 and states <= {"foreground", "background"})


def mapped_modules(pid, app, trial):
    data = subprocess.check_output(["/usr/sbin/lsof", "-nP", "-a", "-p", str(pid), "-d", "txt", "-Fn"],
                                   timeout=3, text=True, errors="replace")
    root = (app / "Contents").resolve()
    paths = {Path(row[1:]).resolve() for row in data.splitlines() if row.startswith("n/")}
    required = {"lib/mullion/aarch64-windows/d3d12core.dll", "lib/mullion/aarch64-unix/winemetal.so"}
    for path in required:
        if (root / path).resolve() not in paths:
            raise RuntimeError(f"Missing mapped {path}")
    translator = "lib/wine/aarch64-windows/libarm64ecfex.dll"
    copy = "prefix/drive_c/windows/system32/libarm64ecfex.dll"
    if (root / translator).resolve() in paths:
        required.add(translator)
    elif (trial / copy).resolve() in paths and digest(trial / copy) == digest(root / translator):
        required.add(copy)
    else:
        raise RuntimeError("Missing mapped FEX or different translator")
    if any(p.name.lower() in ("d3dmetal", "crossarchitecture") or "/dxvk/" in str(p).lower() for p in paths):
        raise RuntimeError("Ambiguous runtime mapping")
    return dict(sampledPID=pid, translator="FEX", mappedBackends=["Mullion"], paths=sorted(required),
                modules=sorted(Path(path).name for path in required), sampledAfterReplay=True)


def prepare(cli, app, root, name, exe):
    folder = root / name
    home = root / ("home-" + name[0])
    trial = home / "trial"
    home.mkdir(exist_ok=True)
    folder.mkdir()
    args = [cli, "trial", "--engine-app", app, "--workspace", trial, "--backend", "dxmt", "--mullion-mode", "v8",
            "--fex-disk-cache", "--gpu-trace", exe]
    env = {k: os.environ[k] for k in ("PATH", "USER", "TMPDIR", "LOGNAME") if k in os.environ}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), LANG="en_US.UTF-8")
    return folder, trial, args, env


def capture_trial(args, env, folder, app, trial, wait, inspect_output=None):
    deadline = time.monotonic() + wait
    while True:
        try:
            return checks["capture"](args, env, folder, app, trial, probe=True, footprint_limit=MAX_FOOTPRINT,
                                     inspect_output=inspect_output)
        except RuntimeError:
            remaining = int(deadline - time.monotonic())
            if remaining <= 0 or (folder / "bridge.log").exists():
                raise
            preflight(folder.parent, folder.name, remaining)


def upload_stats(text):
    if ("MacBottle trial mullionMode=v8" not in text or "MacBottle Mullion ICB v3 mode=pool" not in text
            or not re.search(r"^verified uploads=64 bytes=1048576\s*$", text, re.M)):
        raise RuntimeError("Unverified upload probe")
    gpu = summarize_gpu(text)
    return dict(gpu=gpu, verified=64, counters=engine_counters(text), **buffers(text, gpu["pid"]))


def check_uploads(cli, apps, ids, root, wait, exe):
    fingerprint = digest(exe)
    results = {}
    for key in tuple(apps)[-2:]:
        name = key + "-probe"
        preflight(root, name, wait)
        app = apps[key]
        if digest(exe) != fingerprint or checks["engine_identity"](app) != ids[key]:
            raise RuntimeError("Upload probe or engine changed")
        folder, trial, args, env = prepare(cli, app, root, name, exe)
        text = capture_trial(args, env, folder, app, trial, wait)
        results[key] = upload_stats(text)
        (folder / "probe.json").write_text(json.dumps(results[key], indent=2, allow_nan=False))
    return dict(executable=fingerprint, results=results)


def run(cli, app, source, root, name, capture, wait=0):
    game = root / "game"
    folder, trial, args, env = prepare(cli, app, root, name, game / "MrQuake2.exe")
    game.mkdir()
    for file in source:
        target = game / file
        target.parent.mkdir(parents=True, exist_ok=True)
        if file == "baseq2/pak0.pak":
            subprocess.run(["/bin/cp", "-c", source[file], target], check=True)
        else:
            shutil.copyfile(source[file], target)
    if capture:
        (game / "capture.request").touch()
    args.extend(["--", *FLAGS.split()])
    pending = game / "observe.request"
    pending.touch()
    pids = set()
    observation = None

    def inspect_output(data):
        nonlocal observation
        pids.update(int(pid) for pid in re.findall(rb"MacBottle GPU timeNs=\d+ pid=(\d+) ", data))
        if observation is None and b"timedemo complete " in data:
            if len(pids) != 1:
                raise RuntimeError("Missing or ambiguous Metal PID")
            observation = mapped_modules(next(iter(pids)), app, trial)
            pending.unlink()

    text = capture_trial(args, env, folder, app, trial, wait, inspect_output)
    if not observation or "stack overflow" in text.lower() or "flight record of exception" in text:
        raise RuntimeError("Missing observation or abnormal shutdown")
    runtime = checks["runtime_evidence"](trial, folder, text, "dxmt", "d3d12", observation)
    gpu = summarize_gpu(text)
    peak = max(gpu.get("processPeakBytes", 0), gpu["sampledPeaksBytes"]["footprint"])
    if gpu["pid"] != runtime["pid"] or peak > MAX_FOOTPRINT:
        raise RuntimeError("GPU trace PID or process footprint mismatch")
    if re.search(r"\berrors=[1-9]|Fatal Error|D3D12 Error|SwapChain Present failed", text, re.I):
        raise RuntimeError("GPU or game error")
    result = dict(name=name, runtime=runtime, gpu=gpu, footprintPeakBytes=peak, **buffers(text, gpu["pid"]),
                  metalPeakBytes=gpu["sampledPeaksBytes"]["metal"], **intervals(game / "frames.csv"))
    if capture:
        image = game / "check.rgba"
        if image.stat().st_size != 1280 * 720 * 4 or len(set(image.read_bytes()[::64])) < 16:
            raise RuntimeError("Missing or blank D3D12 back buffer")
        result["image"] = digest(image)
        image.rename(folder / image.name)
    phases = game / "phases.csv"
    if phases.exists():
        result["phases"] = phase_stats(phases, game / "frames.csv")
        state = game / "focus.txt"
        values = state.read_text()
        if len(values) != result["sampleCount"] + 1 or not set(values) <= set("FBM"):
            raise ValueError("Invalid window state trace")
        result["focus"] = {"F": "foreground", "B": "background"}.get(values[0], "minimized")
        if len(set(values)) > 1:
            result["focus"] = "mixed"
        state.rename(folder / state.name)
        phases.rename(folder / phases.name)
    result["counters"] = engine_counters(text)
    result["queues"] = queue_timings(text)
    (game / "frames.csv").rename(folder / "frames.csv")
    (folder / "result.json").write_text(json.dumps(result, indent=2, allow_nan=False))
    shutil.rmtree(game)
    print(name, result["sampleCount"], "intervals,", round(result["gameFPS"], 2), "FPS", flush=True)
    return result


def compare(cli, control, candidate, bin_dir, output, wait, third=None, cycles=1, upload_probe=None):
    apps = {"A": control, "B": candidate}
    if third:
        apps["C"] = third
    ids = {name: checks["engine_identity"](app) for name, app in apps.items()}
    if len({tuple(sorted(value.items())) for value in ids.values()}) != len(ids):
        raise ValueError("Identical engines")
    source = {file: bin_dir / file for file in ["MrQuake2.exe", "RendererD3D12.dll", "d3dcompiler_47.dll",
                                                "baseq2/pak0.pak"]}
    for shader in ("Draw2D", "Draw3D", "DrawDebug"):
        file = "src/renderers/shaders/hlsl/" + shader + ".fx"
        source[file] = bin_dir / file
    files = {k: digest(v) for k, v in source.items()}
    if files["baseq2/pak0.pak"] != PAK:
        raise ValueError("Expected Quake II 3.14 demo data")
    order = list(sequence(apps, cycles))
    output.mkdir(mode=0o700)
    report = dict(engines=ids, game=files, flags=FLAGS, rows=[])
    if upload_probe:
        report["uploads"] = check_uploads(cli, apps, ids, output, wait, upload_probe)
    for name in order:
        preflight(output, name, wait)
        app = apps[name[0]]
        if checks["engine_identity"](app) != ids[name[0]] or any(digest(v) != files[k] for k, v in source.items()):
            raise RuntimeError("Game or engine changed")
        row = run(cli, app, source, output, name, name.endswith("image"), wait)
        rows = report["rows"]
        if rows and row["sampleCount"] != rows[0]["sampleCount"]:
            raise ValueError("Different frame counts")
        if rows and "image" in row and row["image"] != rows[0]["image"]:
            raise ValueError("Back buffers differ, inspect images before comparing")
        rows.append(row)
    report.update(summarize(rows, apps, cycles))
    (output / "comparison.json").write_text(json.dumps(report, indent=2, allow_nan=False))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Run the instrumented Windows MrQuake2 D3D12 demo")
    for arg in ("cli", "control", "candidate", "bin", "output"):
        parser.add_argument(arg, type=lambda x: Path(x).resolve())
    parser.add_argument("--wait", type=int, default=0)
    parser.add_argument("--third", type=lambda x: Path(x).resolve())
    parser.add_argument("--upload-probe", type=lambda x: Path(x).resolve())
    parser.add_argument("--cycles", type=int, default=1)
    args = parser.parse_args()
    if args.wait < 0 or args.cycles < 1:
        parser.error("Wait must be nonnegative and cycles must be positive")
    with GUARD.open("rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        compare(args.cli, args.control, args.candidate, args.bin, args.output, args.wait, args.third, args.cycles,
                args.upload_probe)
