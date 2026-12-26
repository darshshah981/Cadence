#!/usr/bin/env python3
"""Check complete paired output from Probe.swift and summarize authorization cost."""
import csv
import hashlib
import io
import json
import math
from pathlib import Path
import random
import sys

# Per batch, deduced from the schedule, independent of either authorization design.
# Each of 64 sessions offers five consumed tickets again, queues those five plus
# one unconsumed ticket, and 63 successors also challenge a live reservation.
SHAPES = {"steady": (767, 0), "retry": (1087, 0), "cancel": (959, 64),
          "replace": (895, 64), "focus": (1087, 0)}
EFFECTS = ("capture", "provider", "editor", "pasteboard", "history")
ERRORS = ("stale", "wrong", "duplicate", "missing", "lease_errors")
DESIGNS = ("incremental", "cancellable")
PAIRS = 128
DRAWS = 5000


def require(ok, message):
    if not ok:
        raise ValueError(message)


def quantile(values, rate):
    return sorted(values)[math.ceil(len(values) * rate) - 1]


def summarize(path):
    raw = path.read_bytes()
    rows = {}
    for line in csv.DictReader(io.StringIO(raw.decode("ascii"))):
        shape, pair = line.pop("shape"), int(line.pop("pair"))
        first = line.pop("first")
        require(shape in SHAPES and -1 <= pair < PAIRS and (shape, pair) not in rows,
                "unknown or repeated pair")
        index = list(SHAPES).index(shape)
        require(first == DESIGNS[(pair + 1 + index) % 2], "unbalanced order")
        row = {k: int(v) for k, v in line.items()}
        require(all(row[k] == 0 for k in ERRORS), "unsafe or missing write")
        require(all(row[k] == 64 for k in EFFECTS) and row["busy"] == 64,
                "different work submitted")
        require((row["rejected"], row["cancellations"]) == SHAPES[shape], "wrong challenge count")
        require(all(row[d + suffix] > 0 for d in DESIGNS for suffix in ("_ns", "_bytes")),
                "missing measurement")
        rows[shape, pair] = row
    require(len(rows) == (PAIRS + 1) * len(SHAPES), "incomplete comparison")
    rng = random.Random(20261226)
    result = {"schema": 1, "csv_sha256": hashlib.sha256(raw).hexdigest(),
              "pairs_per_shape": PAIRS, "sessions_per_batch": 64, "bootstrap_draws": DRAWS,
              "units": "microseconds per 64 sessions", "by_schedule": {}}
    for shape in SHAPES:
        warm = [rows[shape, pair] for pair in range(PAIRS)]
        summary = {}
        for d in DESIGNS:
            times = [row[d + "_ns"] / 1000 for row in warm]
            sizes = [row[d + "_bytes"] for row in warm]
            summary[d] = {"first_observation": rows[shape, -1][d + "_ns"] / 1000,
                          "p50": quantile(times, .5), "p95": quantile(times, .95),
                          "retained_ticket_and_owner_bytes": [min(sizes), max(sizes)]}
        delta = [(row["cancellable_ns"] - row["incremental_ns"]) / 1000 for row in warm]
        medians = [quantile(rng.choices(delta, k=PAIRS), .5) for _ in range(DRAWS)]
        summary["paired_median_delta"] = quantile(delta, .5)
        summary["paired_median_delta_ci95"] = [quantile(medians, p) for p in (.025, .975)]
        result["by_schedule"][shape] = summary
    result["warm_per_design"] = {k: sum(row[k] for (_, i), row in rows.items() if i >= 0)
                                 for k in (*EFFECTS, "rejected", "cancellations", "busy", *ERRORS)}
    return result


if __name__ == "__main__":
    print(json.dumps(summarize(Path(sys.argv[1])), sort_keys=True, indent=2))
