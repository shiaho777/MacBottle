import argparse
import json
import math
import re
from pathlib import Path
from statistics import median


def require(condition, message):
    if not condition:
        raise ValueError(message)


def compare(index, series):
    variable = series["variable"]
    require(variable in ("cachePhase", "cacheDisabled", "dxvkAsync", "frameQueue"), "Unsupported variable")
    source = series["source"]
    require(source in ("metalTrace", "program"), "Choose one frame source")
    by_id = {r["id"]: r for r in index["runs"]}
    fixed = None
    settings = {}
    rows = []
    seen = set()
    groups = {}
    metrics = ("p95Milliseconds", "p99Milliseconds", "onePercentLowFPS")
    for entry in series["runs"]:
        run_id = entry["id"]
        require(run_id in by_id and run_id not in seen, f"Unknown or duplicate run {run_id}")
        seen.add(run_id)
        record = by_id[run_id]
        runtime = record["runtime"]
        snapshot = dict(runtime["snapshot"])
        recipe = runtime.get("recipe") or {}
        app = recipe.get("id", record["programName"])
        benchmark = recipe.get("compatibility") == "benchmark"
        profile = dict(entry["profile"])
        for key in ("build", "scene", "preset", "api", "resolution", "upscaling", "rayTracing",
                    "frameGeneration", "fpsLimit", "launchMode", "cachePhase"):
            require(isinstance(profile.get(key), str) and profile[key].strip(), f"Missing {key} in {run_id}")
        require(re.fullmatch(r"[1-9]\d*x[1-9]\d*", profile["resolution"]), "Invalid resolution")
        require(entry.get("completed") is True and entry.get("imageChecked") is True,
                f"Unconfirmed scene or graphics in {run_id}")
        require(record["status"] == "finished" and not record.get("visualIssue") and not record.get("crashDetected"),
                f"Failure or visual issue in {run_id}")
        require(snapshot.get("gameBuild") and snapshot.get("components") and not runtime["buildID"].endswith("-unknown"),
                "Unverified executable or engine")
        require(snapshot["route"].get("api") in (None, profile["api"]), "API mismatch")
        if app == "steam.3132990" or record["programName"].lower() == "b1_benchmark.exe":
            require(app == "steam.3132990" and benchmark and profile["api"] == "d3d12"
                    and profile["launchMode"] == "standard", "Expected standalone Wukong D3D12 benchmark")
        layer = record.get("metalFrameTrace") if source == "metalTrace" else None
        stats = layer["stats"] if layer else record.get("frameStats")
        if source == "metalTrace":
            require(layer and layer.get("processName"), "Missing Metal layer")
        require(stats and stats.get("source") == source and stats["sampleCount"] >= 100,
                f"Need at least 100 {source} intervals for {run_id}")
        require(all(math.isfinite(stats[k]) and stats[k] > 0 for k in metrics), "Invalid tail statistics")
        unknown = record.get("exitCode") is None
        if unknown:
            require(recipe.get("installer") == "steam" and layer and layer["processID"] == record.get("hostProcessID"),
                    "Unknown exit requires a matched Steam Metal layer")
        else:
            require(record["exitCode"] == 0 and record.get("runtimeConfirmed"), "Unverified exit")
        digest = snapshot.pop("settingsDigest")
        value = profile.pop("cachePhase") if variable == "cachePhase" else snapshot.pop(variable)
        require(value is not None, "No measured variable")
        if variable == "cacheDisabled":
            state = next((c for c in record.get("caches", []) if c["name"] == "DXVK State"), None)
            require(state and state["mode"] == ("disabled" if value else "managed"), "Cache state mismatch")
        key = json.dumps(value, ensure_ascii=False) if not isinstance(value, str) else value
        context = (record["programKey"], record["bottleKey"], app, benchmark, runtime["engineID"], runtime["buildID"],
                   snapshot, profile, stats.get("targetFPS"), layer and layer["processName"])
        if fixed is None:
            fixed = context
        require(fixed == context, "Multiple variables changed or different games, builds, devices or scenes")
        scope = "all" if variable == "cachePhase" else key
        require(settings.setdefault(scope, digest) == digest, "Settings changed within a group")
        row = dict(id=run_id, value=value, exitUnknown=unknown, sampleCount=stats["sampleCount"],
                   caches=record.get("caches"), spawnSeconds=record.get("spawnSeconds"),
                   **{k: stats[k] for k in metrics})
        rows.append(row)
        groups.setdefault(key, []).append(row)
    require(len(groups) >= 2, "At least two conditions are required")
    summary = {key: dict(runs=len(group), **{k: median(r[k] for r in group) for k in metrics})
               for key, group in groups.items()}
    return dict(workload=app, benchmarkOnly=benchmark, profile=profile, source=source, variable=variable,
                engine=runtime["buildID"], chip=snapshot["chip"], system=snapshot["system"],
                gameBuild=snapshot["gameBuild"], groups=summary, rows=rows)


def main():
    parser = argparse.ArgumentParser(description="Compare controlled local game runs without updating ratings")
    parser.add_argument("index", type=Path)
    parser.add_argument("series", type=Path)
    args = parser.parse_args()
    try:
        report = compare(json.loads(args.index.read_bytes()), json.loads(args.series.read_bytes()))
    except (OSError, ValueError, TypeError, KeyError) as error:
        parser.error(str(error))
    print(json.dumps(report, indent=2, ensure_ascii=False, allow_nan=False))


if __name__ == "__main__":
    main()
