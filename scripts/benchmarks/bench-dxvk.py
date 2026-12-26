import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import runpy
import shutil
import statistics
import struct
import subprocess
import time

probes = runpy.run_path(str(Path(__file__).with_name("probe-fex.py")))


def queue_stats(report, iterations, cpu_micros):
    if not report.is_file() or not 48 < report.stat().st_size <= 1024 * 1024:
        return dict(valid=False, error="Missing queue report")
    data = report.read_bytes()
    hz, cpu, count, gpu, delay, vsync = struct.unpack_from("<6Q", data)
    if not hz or count < 100 or len(data) != 48 + count * 8 or (gpu, delay, vsync) != (iterations, cpu_micros, 1):
        return dict(valid=False, error="Scene mismatch or insufficient intervals")
    ticks = sorted(struct.unpack_from(f"<{count}Q", data, 48))
    if not ticks[0]:
        return dict(valid=False, error="Zero interval")
    seconds = sum(ticks) / hz
    slow = sum(t * 30 > hz for t in ticks)
    percentiles = {f"p{p}": ticks[math.ceil(count * p / 100) - 1] * 1000 / hz for p in (50, 95, 99)}
    return dict(valid=True, frames=count, seconds=seconds, presentsPerSecond=count / seconds,
                renderCPUms=cpu / 10000, over33=slow, slowPerMinute=slow * 60 / seconds, **percentiles)


def medians(rows):
    groups = {}
    for row in rows:
        if row["valid"] and "presentsPerSecond" in row:
            groups.setdefault(f"{row['mode']}-q{row['queue']}", []).append(row)
    fields = ("presentsPerSecond", "p95", "p99", "slowPerMinute", "renderCPUms")
    return {group: {"runs": len(runs), **{k: statistics.median(r[k] for r in runs) for k in fields}}
            for group, runs in groups.items()}


def matrix(args, root, tools):
    home = root / "home"
    prefix = root / "prefix"
    support = home / "Library/Application Support/app.macbottle.MacBottle"
    support.mkdir(parents=True)
    library = args.libraries.resolve()
    (support / "Libraries").symlink_to(library, target_is_directory=True)
    wine = library / "Wine/bin"
    env = {k: os.environ[k] for k in ("PATH", "USER", "LOGNAME", "TMPDIR") if k in os.environ}
    env.update(HOME=str(home), CFFIXED_USER_HOME=str(home), LANG="en_US.UTF-8")
    boot = dict(env, WINEPREFIX=str(prefix), WINEDEBUG="-all", WINEDLLOVERRIDES="winemac.drv=d;winemenubuilder.exe=d")
    scene = prefix / "drive_c/probe"
    rows = []
    metadata = dict(host=platform.machine(), macOS=platform.mac_ver()[0], iterations=args.iterations,
                    cpuMicros=args.cpu_micros, seconds=args.seconds, seed=args.seed, rows=rows,
                    source="D3D11 Present intervals and shader readback")

    scenes = ["shaders"] if args.cache_only else (["frame-queue"] if args.compare_submit else ["shaders", "frame-queue"])

    def run(name, label, queue=0, mode=None, disabled=False):
        exe = scene / (name + ".exe")
        report = exe.with_suffix(".bin")
        settings = {"dxvkFrameQueueLimit": queue, "dxvkAsync": False, "disableDXVKCache": disabled}
        if mode:
            settings["moltenVKMode"] = mode
        if args.cache_only:
            settings["captureWindowsOutput"] = True
        identity = "bottle/" + str(exe.relative_to(prefix))
        key = hashlib.sha256(identity.encode()).hexdigest()[:20]
        (prefix / "Program Settings/ByPath" / (key + ".plist")).write_bytes(plistlib.dumps(settings))
        row = dict(case=label, queue=queue, mode=mode or "MacBottle", cacheEnabled=not disabled, valid=False)
        log = root / (label + ".log")
        started = time.time_ns()
        with log.open("wb") as out:
            command = [args.cli.resolve(), "run", "--by-path", prefix, exe]
            try:
                row["exit"] = subprocess.run(command, env=env, cwd=root, stdout=out, stderr=subprocess.STDOUT,
                                             timeout=100).returncode
            except subprocess.TimeoutExpired:
                row["exit"] = "timeout"
        row["wallSeconds"] = (time.time_ns() - started) / 1e9
        env_log = {}
        output = log.read_text(errors="replace")
        for file in (home / "Library/Logs").rglob("*.log"):
            if file.stat().st_mtime_ns < started:
                continue
            with file.open(errors="replace") as stream:
                header = stream.read(65536)
            runtime = next((s[9:] for s in header.splitlines() if s.startswith("Runtime: ")), None)
            if runtime and str(exe) in header:
                output += "\n" + file.read_text(errors="replace")
                snapshot = json.loads(runtime)
                metadata.setdefault("machine", {k: snapshot[k] for k in ("chip", "gpu", "system", "components")})
                env_log = dict(line.split("=", 1) for line in header.splitlines()
                               if line.startswith(("MVK_CONFIG_", "DXVK_")) and "=" in line)
                row["settingsDigest"] = snapshot["settingsDigest"]
                row["effective"] = snapshot.get("moltenVK")
                row["backend"] = snapshot["route"]["graphics"]
                row["depth"] = snapshot.get("frameQueue")
                index = file.with_name("index.json")
                if index.is_file():
                    runs = json.loads(index.read_bytes())["runs"]
                    record = next((r for r in runs if r["fileName"] == file.name), {})
                    row["caches"] = record.get("caches", [])
                    row["spawnSeconds"] = record.get("spawnSeconds")
                break
        math_mode, submit = {"driver": (None, None), "shaderControlled": ("2", "0"),
                             "synchronous": ("1", "1"), None: ("1", "0")}[mode]
        expected = {"MVK_CONFIG_FAST_MATH_ENABLED": math_mode, "MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS": submit,
                    "DXVK_STATE_CACHE": "0" if disabled else "1", "DXVK_ASYNC": "0"}
        row["observedEnvironment"] = {k: env_log[k] for k in expected if k in env_log}
        if name == "shaders" and report.is_file():
            row.update(probes["shader_stats"](report, output))
        if row["exit"] != 0:
            row["valid"] = False
            row.setdefault("error", f"Program exited with status {row['exit']}")
        elif row.get("backend") != "DXVK" or row.get("depth") != queue or not row.get("effective"):
            row.update(valid=False, error="Unverified DXVK launch or queue setting")
        elif any(env_log.get(k) != v for k, v in expected.items()):
            row.update(valid=False, error="Unexpected effective MoltenVK, DXVK or cache settings")
        elif name == "shaders":
            if not report.is_file():
                row.update(valid=False, error="Missing shader report")
        else:
            row.update(queue_stats(report, args.iterations, args.cpu_micros))
        if report.exists():
            report.rename(root / (label + ".bin"))
        cache = prefix / "drive_c/.macbottle"
        row["stateBytes"] = sum(f.stat().st_size for f in cache.rglob("*.dxvk-cache"))
        if args.cache_only and row["valid"]:
            state = next((item for item in row.get("caches", []) if item["name"] == "DXVK State"), {})
            if disabled:
                verified = state.get("mode") == "disabled" and row["stateBytes"] == rows[-1]["stateBytes"]
            else:
                verified = (state.get("beforeBytes") == (rows[-1]["stateBytes"] if rows else 0)
                            and state.get("afterBytes") == row["stateBytes"] > 0)
            if not verified:
                row.update(valid=False, error="State cache isolation or persistence not verified")
        rows.append(row)
        metadata["median"] = medians(rows)
        (root / "results.json").write_text(json.dumps(metadata, indent=2) + "\n")
        print(label, row["valid"], row.get("p95"), row.get("error", ""), flush=True)
        return row["valid"]

    try:
        with (root / "wineboot.log").open("wb") as out:
            subprocess.run([wine / "wine64", "wineboot", "-i"], env=boot, cwd=root, stdout=out,
                           stderr=subprocess.STDOUT, check=True, timeout=100)
            subprocess.run([wine / "wineserver", "-w"], env=boot, timeout=45, check=True)
        scene.mkdir()
        (prefix / "Program Settings/ByPath").mkdir(parents=True, exist_ok=True)
        config = dict(info=dict(name="DXVK benchmark"), wineConfig=dict(engineID="crossover"),
                      dxvkConfig=dict(dxvk=True, dxvkAsync=False))
        (prefix / "Metadata.plist").write_bytes(plistlib.dumps(config))
        for name in scenes:
            shutil.copy2(tools / (name + ".exe"), scene)
        env.update(MACBOTTLE_PROBE_SEED=str(args.seed), MACBOTTLE_PROBE_GPU_ITERATIONS=str(args.iterations),
                   MACBOTTLE_PROBE_CPU_MICROS=str(args.cpu_micros), MACBOTTLE_PROBE_SECONDS=str(args.seconds))
        cases = ["cold", "warm", "disabled"]
        if args.cache_only:
            cases = ["cold", "warm", "warm-repeat", "disabled", "restored"]
        for case in ([] if args.compare_submit else cases):
            if not run("shaders", case, disabled=case == "disabled"):
                return False
        if args.cache_only:
            return True
        variants = [(0, None), (0, "synchronous")]
        if not args.compare_submit:
            variants[1:1] = [(1, None), (2, None), (3, None), (0, "driver"), (0, "shaderControlled")]
        for i in range(args.rounds):
            for depth, mode in variants:
                if not run("frame-queue", f"r{i + 1}-{mode or 'default'}-q{depth}", depth, mode):
                    return False
            variants.reverse()
        return True
    finally:
        subprocess.run([wine / "wineserver", "-k"], env=boot, timeout=15, check=False)


def main():
    parser = argparse.ArgumentParser(description="Isolated DXVK cache, queue and MoltenVK comparisons")
    parser.add_argument("--cli", type=Path, required=True)
    default = Path.home() / "Library/Application Support/app.macbottle.MacBottle/Libraries"
    parser.add_argument("--libraries", type=Path, default=default)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--graphics-cc", default=shutil.which("zig") or shutil.which("x86_64-w64-mingw32-gcc"))
    parser.add_argument("--seed", type=int, default=time.time_ns() % 4294967296)
    parser.add_argument("--iterations", type=int, default=1024)
    parser.add_argument("--cpu-micros", type=int, default=0)
    parser.add_argument("--seconds", type=int, default=4, choices=range(2, 16))
    parser.add_argument("--rounds", type=int, default=1)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--cache-only", action="store_true", help="Check shader reuse, bypass and restoration")
    group.add_argument("--compare-submit", action="store_true", help="Alternate only the two queue submission modes")
    args = parser.parse_args()
    if not args.graphics_cc or not args.cli.is_file() or not (args.libraries / "Wine/bin/wine64").is_file():
        parser.error("Provide a Windows compiler, MacBottleCmd and MacBottle Wine libraries.")
    if not (0 <= args.seed < 2**32 and 1 <= args.iterations <= 4096 and 0 <= args.cpu_micros <= 10000
            and args.rounds >= 1):
        parser.error("Invalid seed, scene parameters or round count.")
    root = args.output.resolve()
    root.mkdir()
    scenes = ["shaders"] if args.cache_only else (["frame-queue"] if args.compare_submit else ["shaders", "frame-queue"])
    for name in scenes:
        probes["build_scene"](root, args.graphics_cc, f"d3d11-{name}.c", name + ".exe")
    return 0 if matrix(args, root, root) else 1


if __name__ == "__main__":
    raise SystemExit(main())
