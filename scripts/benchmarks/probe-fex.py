import argparse
import hashlib
import json
import os
import platform
import plistlib
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import time

REPORT = r"""
__declspec(dllimport) void *GetStdHandle(int);
__declspec(dllimport) int WriteFile(void *, const char *, unsigned, unsigned *, void *);
static int failed(int result, int code) {
    char message[] = "stage=device HRESULT=0x00000000\n";
    unsigned written;
    for (unsigned i = 0; i < 8; i++) {
        message[sizeof(message) - 3 - i] = "0123456789ABCDEF"[((unsigned)result >> (4 * i)) & 15];
    }
    WriteFile(GetStdHandle(-12), message, sizeof(message) - 1, &written, 0);
    return code;
}
"""

PROBES = {
    "cpu": ("", "int entry(void) { return 37; }"),
    "d3d11": ("D3D11CreateDevice", """
__declspec(dllimport) int D3D11CreateDevice(void*, int, void*, unsigned, const unsigned*,
                                            unsigned, unsigned, void**, unsigned*, void**);
int entry(void) {
    void *device = 0, *context = 0;
    unsigned level = 0;
    int hr = D3D11CreateDevice(0, 1, 0, 0, 0, 0, 7, &device, &level, &context);
    return hr >= 0 && device && context && level >= 0xa000 ? 0 : failed(hr, 71);
}
"""),
    "d3d12": ("D3D12CreateDevice", """
struct guid { unsigned a; unsigned short b, c; unsigned char d[8]; };
__declspec(dllimport) int D3D12CreateDevice(void*, unsigned, const struct guid*, void**);
int entry(void) {
    const struct guid iid = {0x189819f1, 0x1db6, 0x4b57, {0xbe,0x54,0x18,0x21,0x33,0x9b,0x85,0xf7}};
    void *device = 0;
    int hr = D3D12CreateDevice(0, 0xb000, &iid, &device);
    return hr >= 0 && device ? 0 : failed(hr, 72);
}
"""),
}


def build_probes(directory, linker):
    link = [linker, "-flavor", "link"] if Path(linker).name == "rust-lld" else [linker]
    env = os.environ.copy()
    if Path(linker).name == "rust-lld":
        env["DYLD_LIBRARY_PATH"] = str(Path(linker).resolve().parents[3])
    exports = "LIBRARY kernel32.dll\nEXPORTS\nExitProcess\nGetStdHandle\nWriteFile\n"
    (directory / "kernel32.def").write_text(exports, encoding="utf-8")
    subprocess.run(link + ["/lib", "/machine:x64", "/def:kernel32.def", "/out:kernel32.lib"],
                   cwd=directory, env=env, check=True)
    for name, (symbol, code) in PROBES.items():
        source = directory / (name + ".c")
        test = (REPORT if symbol else "") + code.replace("int entry(void)", "static int probe(void)")
        entry = "__declspec(dllimport) __declspec(noreturn) void ExitProcess(unsigned);\n"
        entry += "void entry(void) { ExitProcess((unsigned)probe()); }\n"
        source.write_text(test + "\n" + entry, encoding="utf-8")
        subprocess.run(["xcrun", "clang", "--target=x86_64-pc-windows-msvc", "-ffreestanding", "-O2",
                        "-fno-stack-protector", "-c", source, "-o", name + ".obj"], cwd=directory, check=True)
        inputs = [name + ".obj", "kernel32.lib"]
        if symbol:
            (directory / (name + ".def")).write_text(f"LIBRARY {name}.dll\nEXPORTS\n{symbol}\n", encoding="utf-8")
            subprocess.run(link + ["/lib", "/machine:x64", f"/def:{name}.def", f"/out:{name}.lib"],
                           cwd=directory, env=env, check=True)
            inputs.append(name + ".lib")
        subprocess.run(link + ["/entry:entry", "/subsystem:console", "/nodefaultlib", f"/out:{name}.exe"] + inputs,
                       cwd=directory, env=env, check=True)


def build_scene(directory, compiler, source, name):
    cc = [compiler]
    if Path(compiler).name == "zig":
        cc += ["cc", "-target", "x86_64-windows-gnu"]
    harness = directory / "probe-main.c"
    harness.write_text("void entry(void); int main(void) { entry(); return 0; }\n", encoding="utf-8")
    subprocess.run(cc + ["-O2", harness, Path(__file__).with_name(source).resolve(), "-ld3d11",
                         "-ld3dcompiler_47", "-luser32", "-o", directory / name], check=True)


def build_graphics(directory, compiler, shaders=False, startup=None):
    cc = [compiler]
    if Path(compiler).name == "zig":
        cc += ["cc", "-target", "x86_64-windows-gnu"]
    source = Path(__file__).with_name("d3d-present.c").resolve()
    if startup:
        subprocess.run(cc + ["-O2", source, "-DPROBE_" + startup.upper(), "-DPROBE_RPCSS", "-l" + startup,
                             "-ldxgi", "-luser32", "-lole32", "-ladvapi32", "-o", directory / (startup + ".exe")],
                       check=True)
        return
    cpu = directory / "cpu.c"
    cpu.write_text("int main(void) { return 37; }\n", encoding="utf-8")
    subprocess.run(cc + ["-O2", cpu, "-o", directory / "cpu.exe"], check=True)
    if shaders:
        build_scene(directory, compiler, "d3d11-shaders.c", "shader-probe.exe")
    for name in ["d3d11", "d3d12"]:
        subprocess.run(cc + ["-O2", source, "-DPROBE_" + name.upper(), "-l" + name,
                             "-ldxgi", "-luser32", "-o", directory / (name + ".exe")], check=True)


def shader_stats(path, output=""):
    if not path.is_file() or path.stat().st_size != 72 * 8:
        return {"valid": False, "error": "Missing or incomplete shader report"}
    data = path.read_bytes()
    hz, _, _, cpu, count, draws, wrong, missed = struct.unpack_from("<8Q", data)
    ticks = struct.unpack_from("<64Q", data, 64)
    if not hz or count != len(ticks) or draws != 4 * count or not min(ticks):
        return {"valid": False, "error": "Invalid frequency, intervals or draw count"}
    mismatch = re.search(r"^pixel-mismatch (.+)$", output, re.M)
    if wrong or missed or mismatch:
        return dict(valid=False, wrongPixels=wrong, badFrames=missed, error="Pixel mismatch",
                    firstMismatch=mismatch.group(1) if mismatch else None)
    intervals = sorted(1000 * t / hz for t in ticks)
    return dict(valid=True, frames=count, draws=draws, wrongPixels=0, badFrames=0, renderCPUms=cpu / 10000,
                p50=intervals[31], p95=intervals[60], p99=intervals[63], onePercentLow=1000 / intervals[63],
                over33=sum(t > 1000 / 30 for t in intervals))


def mapped_components(pid, bundle):
    base = (bundle / "Contents").resolve()
    try:
        children = subprocess.check_output(["pgrep", "-P", str(pid)], text=True, timeout=2).split()
        if not children:
            return []
        paths = subprocess.check_output(["lsof", "-nP", "-a", "-p", ",".join(children), "-Fn"],
                                        text=True, timeout=4)
    except (OSError, subprocess.SubprocessError):
        return []
    names = ("mullion", "dxvk", "fex", "d3d11", "dxgi", "d3dmetal", "crossarchitecture", "moltenvk")
    return sorted({line[1:] for line in paths.splitlines() if line.startswith("n" + str(base) + "/")
                   and any(name in line.lower() for name in names)})


def measure_startup(command, env, handle, timeout, timing):
    start = time.monotonic()
    with subprocess.Popen(command, env=env, stdout=handle, stderr=subprocess.STDOUT) as process:
        with Path(handle.name).open("rb") as stream:
            pending = b""
            markers = {b"MacBottle trial stage=wineboot": "bootstrap", b"MacBottle trial stage=program": "program",
                       b"stage=window": "window", b"stage=presented pixel=ff0000ff": "presented",
                       b"stage=rpcss running=1": "rpcss"}
            while True:
                status = process.poll()
                elapsed = time.monotonic() - start
                data = pending + stream.read()
                for token, stage in markers.items():
                    if token in data:
                        timing.setdefault(stage, round(elapsed, 4))
                pending = data[-64:]
                if status is not None:
                    timing["exit"] = round(elapsed, 4)
                    return status
                if elapsed >= timeout:
                    process.kill()
                    raise subprocess.TimeoutExpired(command, timeout)
                time.sleep(0.01)


def execute(command, env, handle, args, inspect):
    with subprocess.Popen(command, env=env, stdout=handle, stderr=subprocess.STDOUT) as process:
        paths = []
        deadline = time.monotonic() + args.timeout
        try:
            if inspect and args.timeout > 8:
                try:
                    return process.wait(timeout=1.5), paths
                except subprocess.TimeoutExpired:
                    paths = mapped_components(process.pid, args.engine_app)
            return process.wait(timeout=max(0, deadline - time.monotonic())), paths
        except subprocess.TimeoutExpired:
            process.kill()
            raise


def cache_sizes(trial):
    root = trial / "prefix/drive_c/.macbottle"
    def size(folder, pattern):
        return sum(path.stat().st_size for path in (root / folder).rglob(pattern)
                   if path.is_file() and not path.is_symlink())
    return dict(fex=size("FEX", "*.foz"), mullion=size("Mullion", "*"),
                dxvkShaders=size("DXVKShaders", "*.dxvk.bin"), dxvkReplay=size("DXVKShaders", "*.dxvk.replay"))


def run_probe(args, root, env, backend, name, repeat):
    label = backend + ("-cross" if args.cross_architecture else "")
    trial = root / label
    command = [args.cli.resolve(), "trial", "--engine-app", args.engine_app.resolve(),
               "--backend", backend, "--workspace", trial]
    if args.cross_architecture:
        command.append("--cross-architecture")
    if backend == "dxvk":
        if getattr(args, "dxvk_async", False):
            command.append("--dxvk-async")
        if getattr(args, "no_dxvk_cache", False):
            command.append("--no-dxvk-cache")
    switches = {"dxmt": "no-mullion-cache", "dxvk": "no-pipeline-replay", "d3dmetal": "pipeline-cache"}
    flag = switches.get(backend)
    if flag and getattr(args, flag.replace("-", "_"), False):
        command.append("--" + flag)
    if getattr(args, "fex_disk_cache", False):
        command.append("--fex-disk-cache")
    before = cache_sizes(trial)
    command.append(root / (name + ".exe"))
    log = root / (f"{label}-{name}" + ("-relaunch" if repeat else "") + ".log")
    shader = name == "shader-probe"
    report = root / "shader-probe.bin"
    paths = []
    if shader and report.exists():
        raise FileExistsError(report)
    timing = {}
    startup = getattr(args, "startup_only", False)
    with log.open("wb") as handle:
        try:
            if startup:
                status = measure_startup(command, env, handle, args.timeout, timing)
            else:
                status, paths = execute(command, env, handle, args, shader and not repeat)
        except subprocess.TimeoutExpired:
            status = "timeout"
            server = args.engine_app / "Contents/MacOS/wineserver"
            if server.is_file() and (trial / "prefix").is_dir():
                try:
                    subprocess.run([server, "-k"], env=dict(env, WINEPREFIX=str(trial / "prefix")),
                                   timeout=15, check=False, stdout=handle, stderr=subprocess.STDOUT)
                except subprocess.TimeoutExpired:
                    pass
    output = log.read_text(errors="replace")
    stages = re.findall(r"^(?:MacBottle trial )?stage=([\w-]+)", output, re.M)
    stage = stages[-1] if stages else "preflight"
    passed = "program" in stages and status == (37 if name == "cpu" else 0)
    if shader:
        stats = shader_stats(report, output)
        if report.exists():
            report.rename(log.with_suffix(".bin"))
        if status == 27:
            stage = "pixel"
            stats.update(valid=False, error="Pixel mismatch")
        if passed:
            stage, passed = ("shaders" if stats["valid"] else "pixel"), stats["valid"]
    elif args.graphics_cc and name != "cpu":
        presented = "stage=presented pixel=ff0000ff" in output
        if presented and not passed and stage == "presented":
            stage = "exit"
        passed = passed and presented
    if not args.graphics_cc and name != "cpu" and passed:
        stage = "device"
    if repeat and "wineboot" in stages:
        stage, passed = "prefix-reuse", False
    if not passed and stage == "wineboot" and re.search(r"shared cache|libSystem\.B\.dylib", output):
        stage = "dyld"
    info = re.search(r"^MacBottle trial engine=(.+)$", output, re.M)
    failure = re.search(r"^.*(?:HRESULT=|dyld\[|Error:|error=|wineboot failed).*$", output, re.M)
    result = dict(backend=backend, probe=name, relaunch=repeat, status=status, passed=passed,
                  stage=stage, log=log.name, engine=info.group(1) if info else None,
                  cacheBefore=before, cacheAfter=cache_sizes(trial),
                  pipelineCacheMessages=output.lower().count("metalsharp: pipeline cache:"),
                  modules=re.findall(r"^module=(.*)$", output, re.M))
    if startup:
        result["stageSeconds"] = timing
        result["rpcssErrors"] = len(re.findall(r"Failed to (?:start|open) RpcSs service", output, re.I))
        if passed and not repeat and "bootstrap" not in timing:
            result.update(passed=False, stage="bootstrap", error="Missing clean-prefix initialization")
        elif passed and (result["rpcssErrors"] or "rpcss" not in timing):
            result.update(passed=False, stage="rpcss", error="RpcSs did not start cleanly")
    if shader:
        result["shaderStats"] = stats if status in (0, 27) and stage in ("pixel", "shaders") else {"valid": False}
        if backend == "dxvk":
            result["dxvkAsync"] = getattr(args, "dxvk_async", False)
            result["cacheEnabled"] = not getattr(args, "no_dxvk_cache", False)
            observed = re.search(r"^info:\s+dxvk\.enableAsync = (True|False)", output, re.M)
            if observed:
                result["observedAsync"] = observed.group(1) == "True"
                if passed and result["observedAsync"] != result["dxvkAsync"]:
                    result.update(passed=False, stage="settings", error="DXVK configuration mismatch")
                    result["shaderStats"] = {"valid": False}
            recorded = re.search(r"Pipeline replay: (\d+) recorded pipelines", output)
            if recorded:
                result["recordedPipelines"] = int(recorded.group(1))
            shaders = re.search(r"Cache: (\d+) shaders", output)
            if shaders:
                result["cachedShaders"] = int(shaders.group(1))
            replay = re.search(r"Pipeline replay: built (\d+) of (\d+) dispatched from (\d+) recorded", output)
            if replay:
                result["pipelineReplay"] = dict(zip(("built", "dispatched", "recorded"), map(int, replay.groups())))
            cache = trial / "prefix/drive_c/.macbottle/DXVKShaders"
            result["cacheBytes"] = sum(p.stat().st_size for p in cache.rglob("*") if p.is_file())
        base = (args.engine_app / "Contents").resolve()
        result["mappings"] = {str(Path(p).relative_to(base)): hashlib.sha256(Path(p).read_bytes()).hexdigest()
                              for p in paths if Path(p).is_file() and Path(p).resolve().is_relative_to(base)}
        if stats.get("error") and status in (0, 27):
            result["error"] = stats["error"]
    route = re.search(r"^MacBottle trial route=(\{.*\})$", output, re.M)
    result["route"] = json.loads(route.group(1)) if route else None
    result["translatorRequested"] = "CrossArchitecture" if args.cross_architecture else "FEX"
    result["translatorModule"] = None
    if any("crossarchitecture.framework/" in key.lower() for key in result.get("mappings", {})):
        result["translatorModule"] = "CrossArchitecture"
    if any("libarm64ecfex." in key.lower() for key in result.get("mappings", {})) or any(
            module.lower().startswith(("libarm64ecfex.dll ", "libwow64fex.dll ")) for module in result["modules"]):
        result["translatorModule"] = "FEX"
        if args.cross_architecture:
            result["fallback"] = "FEX module loaded after requesting CrossArchitecture"
            if passed and getattr(args, "compare_translators", False):
                result.update(passed=False, stage="translator", error=result["fallback"])
    if shader and passed and not repeat and getattr(args, "compare_translators", False):
        if result["translatorModule"] != result["translatorRequested"]:
            result.update(passed=False, stage="translator", error="Requested translator not verified")
            result["shaderStats"] = {"valid": False}
    if not passed and stage in ("preflight", "wineboot", "dyld"):
        result["fallback"] = "Trial unavailable, normal engine unchanged"
    if not passed and "error" not in result:
        result["error"] = failure.group(0) if failure else output[-512:]
    return result


def main():
    parser = argparse.ArgumentParser(description="Probe ARM64/FEX execution and graphics in isolated Wine prefixes.")
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--engine-app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True, help="New directory for prefixes, logs and results")
    compiler = parser.add_mutually_exclusive_group()
    compiler.add_argument("--linker", help="lld-link or rust-lld for device-only probes")
    compiler.add_argument("--graphics-cc", help="Zig or x86_64-w64-mingw32-gcc for pixel readback and Present")
    translator = parser.add_mutually_exclusive_group()
    translator.add_argument("--cross-architecture", action="store_true")
    translator.add_argument("--compare-translators", action="store_true",
                            help="Run FEX then CrossArchitecture with one fixed backend on macOS 27+")
    suites = {"dxmt": ["d3d11", "d3d12"], "dxvk": ["d3d11"], "vkd3d": ["d3d12"], "d3dmetal": ["d3d11", "d3d12"]}
    parser.add_argument("--backend", action="append", choices=suites)
    parser.add_argument("--dxvk-async", action="store_true", help="Explicitly test asynchronous DXVK compilation")
    parser.add_argument("--no-dxvk-cache", action="store_true", help="Do not use DXVK caches in this run")
    parser.add_argument("--fex-disk-cache", action="store_true")
    parser.add_argument("--pipeline-cache", action="store_true")
    parser.add_argument("--no-mullion-cache", action="store_true")
    parser.add_argument("--no-pipeline-replay", action="store_true")
    parser.add_argument("--shaders", action="store_true", help="Measure validated D3D11 shader frame intervals")
    parser.add_argument("--startup-only", action="store_true", help="Time a clean graphics launch and prefix reuse")
    parser.add_argument("--timeout", type=int, default=180)
    args = parser.parse_args()
    if args.startup_only:
        if args.shaders or args.compare_translators or len(args.backend or []) > 1:
            parser.error("Time a single graphics backend with --startup-only.")
        args.backend = args.backend or ["dxmt"]
    if args.fex_disk_cache and (args.compare_translators or args.cross_architecture):
        parser.error("FEX disk caching needs a dedicated FEX trial.")
    requested = args.backend or (["dxmt"] if args.compare_translators else list(suites))
    if ((args.pipeline_cache and "d3dmetal" not in requested) or (args.no_mullion_cache and "dxmt" not in requested)
            or (args.no_pipeline_replay and "dxvk" not in requested)):
        parser.error("Cache options must match a selected graphics backend.")
    if args.compare_translators:
        if len(args.backend or []) > 1:
            parser.error("Choose a single backend to isolate the translator change.")
        args.backend = args.backend or ["dxmt"]
        if int(platform.mac_ver()[0].split(".")[0] or "0") < 27:
            parser.error("Comparing translators requires macOS 27 or newer.")
    if not args.graphics_cc and not args.linker:
        args.graphics_cc = shutil.which("zig") or shutil.which("x86_64-w64-mingw32-gcc")
        args.linker = shutil.which("lld-link")
    if not args.linker and not args.graphics_cc:
        parser.error("Pass --graphics-cc for a complete check or --linker to test device creation only.")
    if args.startup_only and not args.graphics_cc:
        parser.error("Startup timing requires --graphics-cc for pixel and Present verification.")
    if args.shaders:
        if not args.graphics_cc or not any(b != "vkd3d" for b in args.backend or ["dxmt"]):
            parser.error("--shaders requires a graphics compiler and a D3D11 backend.")
        for names in suites.values():
            if "d3d11" in names:
                names.append("shader-probe")
    root = args.output.resolve()
    bundle = args.engine_app.resolve() / "Contents"
    if not args.cli.is_file() or not (bundle / "MacOS/wine").is_file() or not (bundle / "Info.plist").is_file():
        parser.error("Check the MacBottleCmd path and the MetalSharp-Wine application bundle.")
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    metadata = dict(macOS=platform.mac_ver()[0], host=platform.machine(),
                    version=info.get("CFBundleShortVersionString"), build=info.get("CFBundleVersion"),
                    launcherSHA256=hashlib.sha256((bundle / "MacOS/wine").read_bytes()).hexdigest(),
                    mode="present" if args.graphics_cc else "device", shaders=args.shaders,
                    startupOnly=args.startup_only,
                    cacheOptions={name: getattr(args, name) for name in ("fex_disk_cache", "pipeline_cache",
                                  "no_mullion_cache", "no_pipeline_replay", "no_dxvk_cache")},
                    chip=platform.processor(),
                    translators=["FEX", "CrossArchitecture"] if args.compare_translators else
                    ["CrossArchitecture" if args.cross_architecture else "FEX"])
    if sys.platform == "darwin":
        metadata["chip"] = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
        metadata["systemBuild"] = subprocess.check_output(["sw_vers", "-buildVersion"], text=True).strip()
    root.mkdir()
    (root / "engine.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    if args.graphics_cc:
        startup = suites[args.backend[0]][-1] if args.startup_only else None
        build_graphics(root, args.graphics_cc, args.shaders, startup)
    else:
        build_probes(root, args.linker)
    home = root / "home"
    home.mkdir()
    env = dict(os.environ, HOME=str(home))
    results = []
    backends = list(dict.fromkeys(args.backend or ["dxmt", "dxvk", "vkd3d"]))
    for backend, variant in [(b, v) for b in backends for v in metadata["translators"]]:
        args.cross_architecture = variant == "CrossArchitecture"
        names = suites[backend][-1:] if args.startup_only else ["cpu"] + suites[backend]
        for name in names:
            for repeat in ([False, True] if name != "cpu" and args.graphics_cc else [False]):
                result = run_probe(args, root, env, backend, name, repeat)
                results.append(result)
                print(f"{variant} {backend} {name} {result['stage']}: {result['status']}", flush=True)
                (root / "results.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
                if result["stage"] == "dyld" or (args.compare_translators and not result["passed"]):
                    return 1
                if not result["passed"]:
                    break
            if not result["passed"] and (name == "cpu" or result["status"] == "timeout"):
                break
    return 0 if all(item["passed"] for item in results) else 1


if __name__ == "__main__":
    sys.exit(main())
