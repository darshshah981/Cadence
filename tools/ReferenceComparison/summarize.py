"""Validate complete paired runs. Export only non-content timing records and aggregate outcomes."""

import argparse
from collections import Counter
import csv
import json
import math
from pathlib import Path
import random
import statistics

from freeze import digest, require
from measure import SEED, SIDES, TEXT, schedule


def percentile(values, probability):
    ordered = sorted(values)
    if not ordered:
        return None
    return ordered[math.ceil(len(ordered) * probability) - 1]


def timing(values):
    if not values:
        return None, None
    return statistics.median(values), percentile(values, .95)


def rounded(value):
    return None if value is None else round(value, 3)


def interval(values):
    observed = [x for x in values if x is not None]
    if not observed or len(observed) != len(values):
        return None
    return [rounded(percentile(observed, cut)) for cut in (.025, .975)]


def clocks(pairs):
    """Keep paired changes and both full success distributions distinct."""
    outputs = {}
    for side in SIDES:
        values = [pair[side]["elapsed_ns"] / 1e6 for pair in pairs if pair[side]["outcome"] == "verified"]
        outputs[side] = timing(values)
    joint = [p for p in pairs if all(p[s]["outcome"] == "verified" for s in SIDES)]
    deltas = [(p["candidate"]["elapsed_ns"] - p["baseline"]["elapsed_ns"]) / 1e6 for p in joint]
    outputs["paired_change"] = timing(deltas)
    return outputs


def estimates(pairs):
    # A block includes one baseline-first and one candidate-first pair for this clip.
    blocks = [pairs[i:i + 2] for i in range(0, len(pairs), 2)]
    require(all({p["first"] for p in block} == set(SIDES) for block in blocks), "Unbalanced block")
    rng = random.Random(SEED)
    central = clocks(pairs)
    samples = [clocks([pair for block in rng.choices(blocks, k=len(blocks)) for pair in block])
               for _ in range(5000)]
    return {group: {metric: {"ms": rounded(point[i]),
                             "interval_ms": interval([s[group][i] for s in samples])}
                    for i, metric in enumerate(("median", "p95"))} for group, point in central.items()}


def resources(start, end, denominator):
    require(denominator > 0, "No completed trials")
    return {key: round((end[key] - start[key]) / denominator, 1) if end[key] >= start[key] else None
            for key in ("cpu_ns", "energy_nj", "bytes_read", "bytes_written")}


def validate(folder):
    seal = json.loads((folder / "completed.json").read_bytes())
    require(seal == {k: digest(folder / k) for k in ("plan.json", "rows.jsonl")}, "Study changed")
    plan = json.loads((folder / "plan.json").read_bytes())
    require(plan["pilot"] is False and plan["pairs_per_clip"] == 100 and plan["seed"] == SEED and
            plan["schedule"] == schedule(100), "Expected the frozen 300-pair schedule")
    require(set(plan["clips"]) == set(TEXT), "Unknown clip")
    for name, clip in plan["clips"].items():
        require(digest(folder / "clips" / (name + ".pcm")) == clip["pcm_sha256"] and
                digest(folder / "clips" / (name + ".txt")) == clip["reference_sha256"], "Changed fixture")
    rows = [json.loads(line) for line in (folder / "rows.jsonl").read_bytes().splitlines()]
    require(len(rows) == 618 and all(r["side"] in SIDES for r in rows), "Wrong study size or side")
    warm = [x for x in rows if x["phase"] == "warm"]
    require(len(warm) == 600 and rows[14:614] == warm, "Missing or displaced warm results")
    pairs = []
    for index, (name, first) in enumerate(plan["schedule"]):
        pair = {"first": first, "clip": name}
        for position in (0, 1):
            result = warm[index * 2 + position]
            side = result["side"]
            require((side == first) == (position == 0) and result["position"] == position and
                    result["index"] == index and result["clip"] == name, "Wrong timing pair")
            require(result["outcome"] in ("verified", "abstained", "failed", "mismatch"), "Unknown outcome")
            if result["outcome"] in ("verified", "mismatch"):
                require(result["elapsed_ns"] >= result["recognized_ns"] > 0 and
                        type(result["words_match"]) is bool and result["pairs"] > 0, "Invalid timing")
            pair[side] = result
        pairs.append(pair)
    for side in SIDES:
        cold = [x for x in rows if x["side"] == side and x["phase"] != "warm"]
        require([x["phase"] for x in cold] == ["start", "load", "cold", "prime", "prime",
                                               "before_begin", "before_end", "after_begin", "after_end"],
                "Missing or displaced control samples")
        require(cold[0]["pcm"] == {key: value["pcm_sha256"] for key, value in plan["clips"].items()},
                "Loaded PCM mismatch")
        require(cold[1]["outcome"] == "prepared" and cold[1]["prepare_ns"] > 0 and
                all(x["outcome"] == "verified" for x in cold[2:5]) and
                [x["clip"] for x in cold[2:5]] == list(TEXT), "Startup controls failed")
    return seal, plan, rows, pairs


def summarize(folder, output):
    seal, plan, rows, pairs = validate(folder)
    summary = {"schema": 1, "source": seal,
               "reference": {k: plan["environment"][k]["commit"] for k in SIDES},
               "scope": plan["scope"], "clips": plan["clips"], "tools": plan["tools"],
               "runners": plan["binaries"], "cold": {}, "resources": {}, "warm": {}}
    for side in SIDES:
        fixed = {r["phase"]: r for r in rows if r["phase"] not in ("prime", "warm") and r["side"] == side}
        summary["cold"][side] = {
            "prepare_ms": rounded(fixed["load"]["prepare_ns"] / 1e6),
            "first_ordinary_ms": rounded(fixed["cold"]["elapsed_ns"] / 1e6),
            "words_match": fixed["cold"]["words_match"],
            "start_to_prepared": resources(fixed["start"]["usage"], fixed["load"]["usage"], 1),
        }
        count = sum(p[side]["outcome"] == "verified" for p in pairs)
        stats = {"successful": count,
                 "per_success": resources(fixed["before_end"]["usage"], fixed["after_begin"]["usage"], count)
                 if count else None,
                 "peak_footprint_bytes": max(r["usage"]["peak_footprint"] for r in rows if r["side"] == side)}
        for window in ("before", "after"):
            start, end = fixed[window + "_begin"], fixed[window + "_end"]
            seconds = (end["at_ns"] - start["at_ns"]) / 1e9
            require(seconds >= 14.9, "Idle window too short")
            stats[window] = {"seconds": rounded(seconds), "total": resources(start["usage"], end["usage"], 1),
                             "end_footprint_bytes": end["usage"]["footprint"]}
        summary["resources"][side] = stats
    for clip in TEXT:
        group = [p for p in pairs if p["clip"] == clip]
        complete = [p for p in group if all(p[side]["outcome"] == "verified" for side in SIDES)]
        data = {"attempted_pairs": len(group), "complete_pairs": len(complete),
                "different_output_bytes": sum(p["baseline"]["digest"] != p["candidate"]["digest"] for p in complete),
                "timing": estimates(group)}
        for side in SIDES:
            valid = [p[side] for p in group if p[side]["outcome"] == "verified"]
            counts = Counter(p[side]["outcome"] for p in group)
            data[side] = {"counts": {key: counts[key] for key in ("verified", "mismatch", "abstained", "failed")},
                          "words_mismatched": sum(not r["words_match"] for r in valid),
                          "median_event_pairs": statistics.median([r["pairs"] for r in valid]) if valid else None,
                          "median_decode_ms": rounded(timing([r["recognized_ns"] / 1e6 for r in valid])[0]),
                          "median_delivery_ms": rounded(timing([(r["elapsed_ns"] - r["recognized_ns"]) / 1e6
                                                                for r in valid])[0])}
        summary["warm"][clip] = data
    output.mkdir()
    fields = ("index", "position", "clip", "side", "outcome", "recognized_ns", "elapsed_ns",
              "pairs", "checkpoints", "words_match")
    with (output / "timings.csv").open("x", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, extrasaction="ignore", lineterminator="\n")
        writer.writeheader()
        writer.writerows(r for r in rows if r["phase"] == "warm")
    summary["timings_sha256"] = digest(output / "timings.csv")
    with (output / "summary.json").open("x") as handle:
        json.dump(summary, handle, sort_keys=True, indent=2)
        handle.write("\n")
    for clip, data in summary["warm"].items():
        print(clip, data["complete_pairs"], "pairs", [data["timing"][s]["p95"]["ms"] for s in SIDES],
              "ms p95", "different", data["different_output_bytes"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    summarize(args.folder, args.output)
