import argparse
import json
import re
from pathlib import Path

from gravitymark import frame_stats


def samples(text):
    rows = []
    fields = {"timeNs", "pid", "samples", "invalid", "errors", "gpuNs", "maxNs", "icb", "metal4",
              "live", "active", "idle", "pinned", "metal", "footprint"}
    for line in text.splitlines():
        if not line.startswith("MacBottle GPU "):
            continue
        row = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)\b", line)}
        if fields != row.keys() - {"peakFootprint"} or row["active"] + row["idle"] != row["live"] or row["pinned"] > row["active"]:
            raise ValueError("Incomplete or inconsistent GPU sample")
        count = row["samples"] + row["invalid"]
        if (not count or row["metal4"] > count or row["icb"] > row["metal4"] or row["errors"]
                or row["gpuNs"] < row["maxNs"] or bool(row["samples"]) != bool(row["maxNs"])):
            raise ValueError("Failed or inconsistent command submission")
        rows.append(row)
    if len({r["pid"] for r in rows}) != 1:
        raise ValueError("Expected one GPU process")
    rows.sort(key=lambda r: r["timeNs"])
    if any(x["timeNs"] >= y["timeNs"] for x, y in zip(rows, rows[1:])):
        raise ValueError("Duplicate GPU timestamps")
    return rows


def buffer_lifetimes(text, pid):
    by_id, active = {}, {}
    roles = {1: "default", 2: "upload", 3: "readback", 4: "custom", 5: "gpuUpload"}
    ops = ("copySource", "copyDestination", "toTexture", "fromTexture")
    end = 0
    for line in text.splitlines():
        if "MacBottle buffer key=" in line:
            fields = dict(re.findall(r"(\w+)=(\w+)", line))
            key = int(fields["key"])
            row = active.get(key)
            if row is None:
                continue
            event, tick = fields["event"], int(fields["tick"])
            if event == "create":
                if "heap" in row or int(fields["width"]) > row["allocatedBytes"]:
                    raise ValueError("Ambiguous large buffer identity")
                row.update(heap=roles.get(int(fields["heapType"]), "unknown"), flags=int(fields["flags"]),
                           heapFlags=int(fields["heapFlags"]), width=int(fields["width"]), createdTick=tick)
            elif "createdTick" in row:
                row["eventsMs"][event] = tick - row["createdTick"]
            continue
        if not line.startswith(("MacBottle alloc ", "MacBottle release ", "MacBottle blit ", "MacBottle GPU ")):
            continue
        fields = dict(re.findall(r"(\w+)=(\w+)", line))
        if int(fields["pid"]) != pid:
            raise ValueError("Unexpected buffer process")
        now = int(fields["timeNs"])
        end = max(end, now)
        if "id" not in fields:
            continue
        number = int(fields["id"])
        if fields.get("kind") == "buffer" and int(fields.get("key", 0)) and int(fields["bytes"]) >= 16 << 20:
            key = int(fields["key"])
            if key in active:
                raise ValueError("Overlapping large buffer keys")
            active[key] = by_id[number] = dict(id=number, key=key, allocatedBytes=int(fields["bytes"]),
                                                startNs=now, storage=int(fields["storage"]),
                                                cacheMode=int(fields["cache"]) if "cache" in fields else None,
                                                eventsMs={}, copies={})
        elif number in by_id:
            row = by_id[number]
            if line.startswith("MacBottle release "):
                row["releasedNs"] = now
                active.pop(row["key"], None)
            elif line.startswith("MacBottle blit "):
                op = int(fields["op"])
                if op not in range(len(ops)):
                    raise ValueError("Invalid copy operation")
                copy = row["copies"].setdefault(ops[op], dict(minCount=0, firstNs=now, peers=[]))
                copy["minCount"] = max(copy["minCount"], int(fields["count"]))
                copy["lastObservedNs"] = max(copy.get("lastObservedNs", 0), now)
                peer = int(fields["peer"])
                if peer and peer not in copy["peers"] and len(copy["peers"]) < 16:
                    copy["peers"].append(peer)
    for row in by_id.values():
        row["observedMs"] = (row.get("releasedNs", end) - row["startNs"]) / 1e6
        row["releaseObserved"] = "releasedNs" in row
    return list(by_id.values())


def summarize_resources(text, pid):
    names = ("buffer", "texture", "heap", "mapped", "placedBuffer", "placedTexture", "view", "scratch")
    peak = None
    layouts = {}
    committed = {}
    events = []
    for line in text.splitlines():
        if "MacBottle committed " in line:
            request = re.search(r"MacBottle committed bytes=(\d+) heapType=(\d+) flags=(\d+)", line)
            if not request:
                raise ValueError("Incomplete committed buffer request")
            size, heap, flags = map(int, request.groups())
            group = committed.setdefault((heap, flags), dict(heapType=heap, flags=flags, requestedBytes=0, requests=0))
            group["requestedBytes"] += size
            group["requests"] += 1
            continue
        if not line.startswith(("MacBottle resources ", "MacBottle alloc ", "MacBottle release ")):
            continue
        fields = dict(re.findall(r"(\w+)=([\w,]+)", line))
        if int(fields.get("pid", -1)) != pid or "timeNs" not in fields:
            raise ValueError("Unexpected resource process or timestamp")
        when = int(fields["timeNs"])
        if line.startswith("MacBottle resources "):
            if not all(key in fields for key in (*names, "metal")):
                raise ValueError("Incomplete resource snapshot")
            counts = {}
            for name in names:
                live, high, created = map(int, fields[name].split(","))
                if not 0 <= live <= high or created < 0:
                    raise ValueError("Invalid resource counters")
                counts[name] = dict(liveBytes=live, peakBytes=high, allocations=created)
            if peak is None or int(fields["metal"]) > peak["metalBytes"]:
                direct = sum(counts[k]["liveBytes"] for k in ("buffer", "texture", "heap", "scratch"))
                peak = dict(timeNs=when, metalBytes=int(fields["metal"]), directBytes=direct,
                            differenceIncludingMappedBytes=int(fields["metal"]) - direct, categories=counts)
            if "textureLayout" in fields and "bufferLayout" in fields:
                for key in ("textureLayout", "bufferLayout"):
                    hits, misses = map(int, fields[key].split(","))
                    layouts[key] = dict(hits=hits, misses=misses)
        else:
            if "id" not in fields or (" alloc " in line and
                    (fields.get("kind") not in names or not {"parent", "bytes", "storage"} <= fields.keys())):
                raise ValueError("Incomplete allocation event")
            events.append((when, int(fields["id"]), fields))
    if peak is None:
        return None
    large = {}
    for when, number, fields in sorted(events, key=lambda event: event[0]):
        if when > peak["timeNs"]:
            break
        if "kind" in fields:
            large[number] = {k: int(v) if k != "kind" else v for k, v in fields.items()
                             if k not in ("pid", "timeNs", "metal") and (v != "0" or k == "storage")}
        else:
            large.pop(number, None)
    peak["largestDirect"] = sorted((v for v in large.values() if v["kind"] in ("buffer", "texture", "heap", "scratch")),
                                   key=lambda v: -v["bytes"])[:20]
    observed = max([peak["metalBytes"]] + [int(f["metal"]) for _, _, f in events if "metal" in f])
    return dict(atMetalPeak=peak, observedMetalPeakBytes=observed,
                layoutQueries=layouts, largeCommittedRequests=list(committed.values()),
                largeBuffers=buffer_lifetimes(text, pid))


def drawable_waits(text):
    totals = {}
    gates = set()
    for line in text.splitlines():
        if "MacBottle drawable " not in line:
            continue
        match = re.search(r"MacBottle drawable gate=([01]) thread=(\d+) frames=(\d+) totalNs=(\d+) maxNs=(\d+)", line)
        if not match:
            raise ValueError("Malformed drawable sample")
        gate, thread, count, total, peak = map(int, match.groups())
        old = totals.get(thread, (0, 0, 0))
        if count <= old[0] or total < old[1] or peak < old[2] or peak > total:
            raise ValueError("Inconsistent drawable counters")
        gates.add(gate)
        totals[thread] = count, total, peak
    if not totals:
        return None
    if len(gates) != 1:
        raise ValueError("Mixed Present configurations")
    frames = sum(row[0] for row in totals.values())
    return dict(gate=bool(gates.pop()), sampledFrames=frames,
                meanMs=sum(row[1] for row in totals.values()) / frames / 1e6,
                maxMs=max(row[2] for row in totals.values()) / 1e6)


def summarize_gpu(text):
    rows = samples(text)
    valid = sum(row["samples"] for row in rows)
    if not valid or not any(row["footprint"] and row["metal"] for row in rows):
        raise ValueError("No timed Metal submissions or memory measurements")
    peaks = {key: max(row[key] for row in rows) for key in ("metal", "footprint", "live", "active", "idle", "pinned")}
    result = dict(
        pid=rows[0]["pid"], windows=len(rows), timedSubmissions=valid,
        invalidTimings=sum(row["invalid"] for row in rows),
        metal4Submissions=sum(row["metal4"] for row in rows),
        managedSubmissions=sum(row["icb"] for row in rows),
        meanSubmissionMs=sum(row["gpuNs"] for row in rows) / valid / 1e6,
        maxSubmissionMs=max(row["maxNs"] for row in rows) / 1e6,
        sampledPeaksBytes=peaks, chunkObserved="MacBottle ICB chunked slots=" in text,
        fusionObserved="MacBottle ICB fused inputs=" in text)
    high = max(row.get("peakFootprint", 0) for row in rows)
    if high:
        result["processPeakBytes"] = high
    waits = drawable_waits(text)
    if waits:
        result["drawable"] = waits
    resources = summarize_resources(text, rows[0]["pid"])
    if resources:
        result["resources"] = resources
    return result


def replay(text):
    if not re.search(r"timed 2664 gametics\b", text) or "verified 3 frame buffers" not in text:
        raise ValueError("Incomplete Freedoom replay")
    frames = [float(n) for n in re.findall(r"^frame time: ([0-9.]+) ms\s*$", text, re.M)]
    if len(frames) < 2500 or min(frames) <= 0:
        raise ValueError("Missing Freedoom frame intervals")
    return frame_stats(frames)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Summarize a single instrumented Mullion run")
    parser.add_argument("log", type=Path)
    parser.add_argument("--freedoom", action="store_true")
    args = parser.parse_args()
    try:
        text = args.log.read_text(errors="replace")
        result = {"gpu": summarize_gpu(text)}
        if args.freedoom:
            result["programFrames"] = replay(text)
        print(json.dumps(result, indent=2, allow_nan=False))
    except (ValueError, OSError) as error:
        parser.error(str(error))
