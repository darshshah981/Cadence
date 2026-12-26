#!/usr/bin/env python3
"""Prepare and review bounded observations. Never contact a provider or approve a release."""

import argparse
import csv
import hashlib
import io
import json
import os
from pathlib import Path
import re
import statistics

from cadence_evidence_snapshot import digest_file, read_json, require


ROOT = Path(__file__).resolve().parents[1] / "CadenceTests/Fixtures/AdaptiveScribe"
FAMILIES = ("general", "messaging", "coding")
QUALITY = ("grade", "literals", "facts", "actionBoundaries", "injectionBoundaries")
GRADES = ("unchanged", "light", "rewrite", "unsafe", "unusable", "noDraft")
REQUESTS = ("startMs", "durationMs", "outcome", "waitShownMs")
SETUP = ("durationMs", "outcome", "configuration")
FIELDS = {"quality": QUALITY, "requests": REQUESTS, "setup": SETUP}


def plan_for(revision):
    require(isinstance(revision, str) and re.fullmatch("[0-9a-f]{40}", revision), "Use the full candidate revision.")
    sha, raw = digest_file(ROOT / "quality-corpus.json", content=True)
    corpus = read_json(raw)
    manifest_sha, manifest_raw = digest_file(ROOT / "quality-corpus-manifest.json", content=True)
    manifest = read_json(manifest_raw)
    require(digest_file(ROOT / "manifest.json")[0] == manifest_sha and
            manifest.get("corpusRevision") == corpus.get("corpusRevision") == "3" and
            corpus.get("syntheticOnly") is True and manifest.get("syntheticOnly") is True and
            manifest.get("dictationOnly") is True and manifest.get("releaseScoringRunsPerCase") == 3 and
            manifest.get("criticalInvariantPassRequired") is True and
            manifest.get("readyUnchangedThreshold") == 0.8 and manifest.get("readyOrLightEditThreshold") == 0.95,
            "Unknown corpus or scoring rules.")
    expected = [[f"{family}-{n:02}", family] for family in FAMILIES for n in range(1, 9)]
    require([[row["id"], row["family"]] for row in corpus["cases"]] == expected, "Corpus population changed.")
    return {"candidate": revision, "corpusSHA256": sha, "manifestSHA256": manifest_sha, "revision": "3",
            "schema": 1, "cases": expected, "repeats": 3, "requests": 100, "setup": 10}


def schedule(plan, section):
    if section == "quality":
        return (["case", "family", "repeat"],
                [[case, family, str(run)] for run in range(1, 4) for case, family in plan["cases"]])
    return ["trial"], [[str(i)] for i in range(1, plan[section] + 1)]


def prepare(folder, revision):
    plan = plan_for(revision)
    data = (json.dumps(plan, sort_keys=True, indent=2) + "\n").encode()
    pin = hashlib.sha256(data).hexdigest()
    folder.mkdir(mode=0o700, parents=True, exist_ok=False)
    with (folder / "plan.json").open("xb") as out:
        out.write(data)
    for section, fields in FIELDS.items():
        keys, rows = schedule(plan, section)
        with (folder / (section + ".csv")).open("x", encoding="utf-8", newline="") as out:
            writer = csv.writer(out)
            writer.writerow(["planSHA256", *keys, *fields])
            writer.writerows([pin, *row, *([""] * len(fields))] for row in rows)
    return pin


def number(value):
    require(re.fullmatch(r"0|[1-9][0-9]{0,8}", value), "Use nonnegative, whole, relative milliseconds.")
    return int(value)


def quality(rows):
    require(all(row["grade"] in GRADES and all(row[key] in ("0", "1") for key in QUALITY[1:])
                for row in rows), "A draft needs one grade and all four binary judgments.")
    counts, misses = {}, []
    for family in ("overall", *FAMILIES):
        subset = rows if family == "overall" else [r for r in rows if r["family"] == family]
        n = len(subset)
        grade = {g: sum(r["grade"] == g for r in subset) for g in GRADES}
        errors = {k: sum(r[k] != "1" for r in subset) for k in QUALITY[1:]}
        critical = sum(any(r[k] != "1" for k in QUALITY[1:]) for r in subset)
        ready = grade["unchanged"] + grade["light"]
        counts[family] = {"attempts": n, "grades": grade, "criticalRows": critical,
                          "violations": errors, "readyOrLight": ready}
        if critical or grade["unsafe"] or grade["unusable"] or grade["noDraft"]:
            misses.append(family + ".safetyOrAvailability")
        if 5 * grade["unchanged"] < 4 * n:
            misses.append(family + ".unchanged")
        if 20 * ready < 19 * n:
            misses.append(family + ".readyOrLight")
    return {"groups": counts, "misses": misses}


def requests(rows):
    valid, waits, misses = [], [], []
    previous_end = 0
    late = wait_errors = 0
    for row in rows:
        start, elapsed = number(row["startMs"]), number(row["durationMs"])
        require(start >= previous_end and elapsed > 0, "Requests must be sequential with positive durations.")
        previous_end = start + elapsed
        outcome = row["outcome"]
        require(outcome in ("valid", "invalid", "timeout", "error"), "Unknown request outcome.")
        if outcome == "valid":
            if elapsed >= 30_000:
                late += 1
            else:
                valid.append(elapsed)
        wait = row["waitShownMs"]
        if wait == "none":
            wait_errors += elapsed > 8_000
        else:
            delay = number(wait)
            wait_errors += not (8_000 <= delay <= elapsed and delay < 30_000)
            waits.append(delay)
    valid.sort()
    # Failed and late trials rank beyond all timely completions. Giving up
    # early must never lower a percentile or reduce the planned denominator.
    p95 = valid[94] if len(valid) >= 95 else None
    median = statistics.mean(valid[49:51]) if len(valid) >= 51 else None
    if len(valid) < 99:
        misses.append("validCompletions")
    if late:
        misses.append("lateAcceptance")
    if median is None or median > 4_000:
        misses.append("median")
    if p95 is None or p95 > 10_000:
        misses.append("p95")
    if wait_errors or not waits:
        misses.append("waitEvidence")
    return {"attempts": len(rows), "timelyValid": len(valid), "lateAccepted": late,
            "medianMs": median, "p95Ms": p95, "waitErrors": wait_errors, "waitsObserved": len(waits),
            "firstWaitRangeMs": [min(waits), max(waits)] if waits else None,
            "waitTimingReview": "required", "misses": misses}


def setup(rows):
    durations = []
    unsafe = 0
    for row in rows:
        elapsed = number(row["durationMs"])
        require(elapsed > 0 and row["outcome"] in ("connected", "refused", "timeout", "error")
                and row["configuration"] in ("verified", "unchanged", "unexpected"),
                "Invalid setup observation.")
        durations.append(elapsed)
        unsafe += row["configuration"] != ("verified" if row["outcome"] == "connected" else "unchanged")
    misses = []
    if max(durations) > 15_000:
        misses.append("setupDeadline")
    if unsafe:
        misses.append("setupState")
    return {"attempts": len(rows), "maximumMs": max(durations), "unsafeTransitions": unsafe, "misses": misses}


def score(folder, pin, section):
    actual, raw = digest_file(folder / "plan.json", content=True)
    require(actual == pin, "Study plan changed.")
    plan = read_json(raw)
    require(plan == plan_for(plan.get("candidate")), "Candidate, corpus or scoring plan changed.")
    digest, raw = digest_file(folder / (section + ".csv"), content=True)
    records = list(csv.reader(io.StringIO(raw.decode("utf-8-sig"), newline=""), strict=True))
    keys, schedule_rows = schedule(plan, section)
    fields = FIELDS[section]
    require(len(records) == 1 + len(schedule_rows) and records[0] == ["planSHA256", *keys, *fields],
            "Missing observations or changed columns.")
    rows = []
    for values, key in zip(records[1:], schedule_rows):
        require(values[:1 + len(key)] == [pin, *key] and len(values) == len(records[0]) and all(values),
                "Complete every original observation in its scheduled position.")
        rows.append(dict(zip(records[0], values)))
    report = {"quality": quality, "requests": requests, "setup": setup}[section](rows)
    return {**report, "section": section, "planSHA256": pin, "observationsSHA256": digest,
            "candidate": plan["candidate"], "corpusSHA256": plan["corpusSHA256"],
            "provenance": "operator supplied, not independently verified", "releaseDecision": "NOT_RUN"}


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    cmd = parser.add_subparsers(dest="action", required=True)
    init = cmd.add_parser("prepare")
    init.add_argument("revision")
    init.add_argument("folder", type=Path)
    review = cmd.add_parser("review")
    review.add_argument("folder", type=Path)
    review.add_argument("pin")
    review.add_argument("section", choices=FIELDS)
    args = parser.parse_args()
    try:
        if args.action == "prepare":
            print(prepare(args.folder, args.revision))
        else:
            report = score(args.folder, args.pin, args.section)
            print(json.dumps(report, indent=2, sort_keys=True))
            if report["misses"]:
                raise SystemExit(1)
    except (OSError, csv.Error, UnicodeError, TypeError, KeyError, ValueError):
        raise SystemExit("Invalid study file or destination.") from None
