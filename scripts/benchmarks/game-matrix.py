import argparse
import json
import math
import re
from pathlib import Path
from statistics import median


def require(condition, message):
    if not condition:
        raise ValueError(message)


def scene_stats(entry):
    samples = entry.get("frameIntervalsMS")
    require(isinstance(samples, list) and len(samples) >= 100, "Insufficient scene frames")
    require(all(type(t) in (float, int) and math.isfinite(t) and t > 0 for t in samples),
            "Invalid frame duration")
    values = sorted(samples)
    count = len(values)
    tail = values[-max(1, count // 100):]
    return dict(source="scene", sampleCount=count, p95Milliseconds=values[math.ceil(count * .95) - 1],
                p99Milliseconds=values[math.ceil(count * .99) - 1], onePercentLowFPS=1000 * len(tail) / sum(tail))


def runtime_condition(runtime, snapshot, record, failed):
    route = snapshot["route"]
    observed = record.get("observation") or {}
    require(not snapshot.get("diagnostics") and not observed.get("environmentDifferences")
            and len(observed.get("mappedBackends") or []) <= 1, "Uncontrolled runtime")
    require(snapshot.get("settingsDigest") and (snapshot.get("workload") or "").strip(), "Missing scene or settings")
    if not failed:
        require(route["graphics"] == "engineDefault" or observed.get("graphics") == route["graphics"],
                "Unconfirmed renderer")
    value = f'{runtime["engineID"]} / {runtime["buildID"]} / {route["graphics"]}'
    fixed = {k: snapshot.get(k) for k in ("gameBuild", "gameVersion", "recipeRevision", "system",
                                          "chip", "gpu", "frameLimit", "workload", "settingsDigest")}
    fixed["route"] = {k: route.get(k) for k in ("mac", "program", "api")}
    fixed["requestedReadAhead"] = record.get("requestedReadAhead")
    return value, fixed


def compare(index, series):
    variable = series["variable"]
    cross = variable == "runtime"
    require(cross or variable in ("cachePhase", "cacheDisabled", "dxvkAsync", "frameQueue"), "Unsupported variable")
    source = series["source"]
    require(source in ("metalTrace", "program") or (cross and source == "scene"), "Choose one frame source")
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
        benchmark = recipe.get("compatibility") == "benchmark" or record["programName"].lower() == "gravitymark.exe"
        profile = dict(entry["profile"])
        for key in ("build", "scene", "preset", "api", "resolution", "upscaling", "rayTracing",
                    "frameGeneration", "fpsLimit", "launchMode", "cachePhase"):
            require(isinstance(profile.get(key), str) and profile[key].strip(), f"Missing {key} in {run_id}")
        require(re.fullmatch(r"[1-9]\d*x[1-9]\d*", profile["resolution"]), "Invalid resolution")
        observed = record.get("observation") or {}
        failed = record["status"] == "failed" or bool(record.get("crashDetected") or record.get("visualIssue")
                                                      or observed.get("presentationFailed"))
        require(record["status"] in ("finished", "failed") and (not failed or cross), "Incomplete or failed run")
        if not failed:
            require(entry.get("completed") is True and entry.get("imageChecked") is True,
                    f"Unconfirmed scene or graphics in {run_id}")
        require(snapshot.get("gameBuild") and snapshot.get("components") and not runtime["buildID"].endswith("-unknown"),
                "Unverified executable or engine")
        require(snapshot["route"].get("api") in (None, profile["api"]), "API mismatch")
        if app == "steam.3132990" or record["programName"].lower() == "b1_benchmark.exe":
            require(app == "steam.3132990" and benchmark and profile["api"] == "d3d12"
                    and profile["launchMode"] == "standard", "Expected standalone Wukong D3D12 benchmark")
        layer = record.get("metalFrameTrace") if source == "metalTrace" else None
        if cross:
            value, condition = runtime_condition(runtime, snapshot, record, failed)
            context = (record["programKey"], record["bottleKey"], app, benchmark, condition, profile)
            if fixed is None:
                fixed = context
            require(fixed == context, "Game, device, settings or scene changed")
            require(settings.setdefault(value, snapshot) == snapshot, "Runtime components changed")
            row = dict(id=run_id, value=value, failed=failed, crashed=bool(record.get("crashDetected")),
                       exitCode=record.get("exitCode"), spawnSeconds=record.get("spawnSeconds"),
                       firstWindowSeconds=observed.get("firstWindowSeconds"), observedBackend=observed.get("graphics"))
            rows.append(row)
            groups.setdefault(value, []).append(row)
            if failed:
                continue
        stats = layer["stats"] if layer else record.get("frameStats")
        if source == "scene":
            stats = scene_stats(entry)
        if source == "metalTrace":
            require(layer and layer.get("processName"), "Missing Metal layer")
            if cross:
                pid = (record.get("observation") or {}).get("sampledPID") or record.get("hostProcessID")
                require(pid and layer.get("processID") == pid, "Mismatched Metal process")
        require(stats and stats.get("source") == source and stats["sampleCount"] >= 100,
                f"Need at least 100 {source} intervals for {run_id}")
        require(all(math.isfinite(stats[k]) and stats[k] > 0 for k in metrics)
                and stats["p99Milliseconds"] >= stats["p95Milliseconds"], "Invalid tail statistics")
        unknown = record.get("exitCode") is None
        if unknown:
            require(recipe.get("installer") == "steam" and layer and layer["processID"] == record.get("hostProcessID"),
                    "Unknown exit requires a matched Steam Metal layer")
        else:
            require(record["exitCode"] == 0 and record.get("runtimeConfirmed"), "Unverified exit")
        if cross:
            series_key = (stats.get("targetFPS"), layer and layer["processName"])
            require(settings.setdefault(None, series_key) == series_key, "Frame target or process changed")
            row.update(sampleCount=stats["sampleCount"], **{k: stats[k] for k in metrics})
            continue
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
    if cross:
        summary = {}
        for key, group in groups.items():
            good = [row for row in group if not row["failed"]]
            values = dict(runs=len(group), completed=len(good), failures=len(group) - len(good),
                          crashes=sum(row["crashed"] for row in group))
            require(len({row["observedBackend"] for row in good}) <= 1, "Observed backend changed within a group")
            for field in (*metrics, "spawnSeconds", "firstWindowSeconds"):
                samples = [row[field] for row in good if row.get(field) is not None]
                if samples:
                    values[field] = median(samples)
            summary[key] = values
        return dict(workload=app, benchmarkOnly=benchmark, profile=profile, variable=variable, source=source,
                    fixed=condition, groups=summary, rows=rows)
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
