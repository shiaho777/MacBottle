import argparse
import json
import math
from pathlib import Path
import re
from statistics import mean


def frame_stats(intervals):
    ordered = sorted(intervals)
    count = len(ordered)
    slow = ordered[-max(1, count // 100):]
    duration = sum(intervals) / 1000
    return dict(durationSeconds=duration, sampleCount=count, averageFPS=count / duration,
                p95Milliseconds=ordered[math.ceil(count * 0.95) - 1],
                p99Milliseconds=ordered[math.ceil(count * 0.99) - 1],
                onePercentLowFPS=1000 * len(slow) / sum(slow), maxMilliseconds=ordered[-1],
                over100ms=sum(t > 100 for t in intervals), over60FPSBudget=sum(t > 1000 / 60 for t in intervals))


def summarize(folder, expected_api="d3d12"):
    log = (folder / "GravityMark.log").read_text(encoding="utf-8-sig")
    log = re.split(r"^GravityMark [0-9.]+ Started ", log, flags=re.M)[-1]
    api = {"d3d11": "Direct3D11", "d3d12": "Direct3D12"}[expected_api]
    ready = re.findall(r"GravityMark ([0-9.]+) (Direct3D\d+) is Ready in ([0-9.]+) s", log)
    if len(ready) != 1 or log.count("Benchmark Finished") != 1 or ready[0][1] != api:
        raise ValueError(f"Expected one completed {api} run")
    if set(re.findall(r"API: (Direct3D\d+)", log)) != {api}:
        raise ValueError("Unexpected or ambiguous graphics API")
    version, _, seconds = ready[0]
    if f"GravityMark {version} Done" not in log:
        raise ValueError("Incomplete benchmark log")
    fields = dict(re.findall(r"ms: (Score|Time|FPS|Resolution|Antialiasing|Asteroids): (.+)$", log, re.M))
    intervals = []
    steady = []
    scenes = {}
    previous = None
    with (folder / "times.csv").open(encoding="utf-8-sig") as stream:
        for index, line in enumerate(stream):
            number, clock, delta, scene = line.split()
            now, elapsed = float(clock), float(delta)
            if number != f"{index}:" or not scene.isdigit() or not all(map(math.isfinite, (now, elapsed))):
                raise ValueError(f"Invalid frame {index}")
            if previous is None:
                origin = now
                if elapsed != 0:
                    raise ValueError("Missing initial timestamp")
            else:
                if elapsed <= 0 or abs(now - previous - elapsed) > 0.000002:
                    raise ValueError(f"Inconsistent interval at frame {index}")
                intervals.append(elapsed * 1000)
                if previous - origin >= 5:
                    steady.append(intervals[-1])
                    scenes.setdefault(scene, []).append(intervals[-1])
            previous = now
    count = len(intervals)
    duration = sum(intervals) / 1000
    reported = float(fields["Time"].split()[0])
    if count < 100 or count != int(fields["Score"]) or not math.isclose(duration, reported, abs_tol=0.1):
        raise ValueError("Frame count or duration does not match the benchmark log")
    fps = float(fields["FPS"])
    if not math.isfinite(fps) or abs(count / duration - fps) > 0.1:
        raise ValueError("Frame rate does not match the benchmark log")
    return dict(benchmarkOnly=True, version=version, api=expected_api, resolution=fields["Resolution"],
                antialiasing=fields["Antialiasing"], asteroids=int(fields["Asteroids"].replace(",", "")),
                readySeconds=float(seconds), reportedFPS=fps, **frame_stats(intervals),
                afterFiveSeconds=frame_stats(steady) if steady else None,
                scenesAfterFiveSeconds={key: frame_stats(values) for key, values in scenes.items()})


def repeated(folders, expected_api="d3d12"):
    if len({path.resolve() for path in folders}) != len(folders):
        raise ValueError("Each run needs its own folder")
    runs = [summarize(folder, expected_api) for folder in folders]
    workload = ("version", "api", "resolution", "antialiasing", "asteroids")
    if any(run[key] != runs[0][key] for run in runs for key in workload):
        raise ValueError("Mismatched GravityMark workloads")
    metrics = ("readySeconds", "reportedFPS", "p95Milliseconds", "p99Milliseconds", "onePercentLowFPS")
    return dict(benchmarkOnly=True, runs=runs, totalFrames=sum(run["sampleCount"] for run in runs),
                runMeans={key: mean(run[key] for run in runs) for key in metrics})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Check GravityMark D3D11/D3D12 logs and frame intervals")
    parser.add_argument("--api", choices=("d3d11", "d3d12"), default="d3d12")
    parser.add_argument("folder", type=Path, help="Directory containing GravityMark.log and times.csv")
    parser.add_argument("--repeat", type=Path, action="append", help="Another run under the same conditions")
    args = parser.parse_args()
    try:
        result = repeated([args.folder, *args.repeat], args.api) if args.repeat else summarize(args.folder, args.api)
        print(json.dumps(result, indent=2, allow_nan=False))
    except (KeyError, ValueError, OSError) as error:
        parser.error(str(error))
