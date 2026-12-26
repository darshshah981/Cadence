#!/usr/bin/env python3
"""Prepare two counterbalanced, synthetic writing studies and score complete human observations."""

import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import statistics

FIXTURES = Path(__file__).resolve().parents[2] / "CadenceTests/Fixtures/AdaptiveScribe"
BASELINE = "1a60cbe43180fe105c84e932e1d430a5fb27d4d3"
STUDIES = {"dictation": ("quality-corpus.json", 24, ("baseline", "candidate")),
           "editing": ("refinement-following.json", 8, ("manual", "versions"))}
CAUSAL = ("recognition", "drafting", "delivery")
FIELDS = ("outcome", "elapsedMs", "reviewMs", "recoveryMs", *CAUSAL, "retries", "trust", "critical")
ORDER = ("round", "case", "arm")
OUTCOMES = ("usable", "failed", "abandoned")


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def small_file(path):
    require(not path.is_symlink() and path.is_file() and path.stat().st_size <= 1_048_576,
            "Expected a bounded regular study file.")
    return path.read_bytes()


def schedule(study, candidate, seed):
    require(study in STUDIES and isinstance(candidate, str)
            and re.fullmatch("[0-9a-f]{40}", candidate) and candidate != BASELINE,
            "Use a distinct, full candidate git revision.")
    require(isinstance(seed, str) and re.fullmatch("[0-9a-f]{32}", seed), "Invalid schedule seed.")
    file, count, arms = STUDIES[study]
    raw = small_file(FIXTURES / file)
    corpus = json.loads(raw)
    cases = corpus["cases"]
    require(corpus["syntheticOnly"] is True and len(cases) == count
            and len(set(case["id"] for case in cases)) == count, "Unexpected source population.")
    key = "spoken" if study == "dictation" else "baseDraft"
    words = {case["id"]: len(case[key].split()) for case in cases}
    require(all(re.fullmatch("[a-z0-9-]+", case) and value > 0 for case, value in words.items()),
            "Unexpected identifier or source length.")
    # Alternate first arm within each family, carrying parity across odd groups.
    # The second round reverses the arm, maintaining a full round between repeats.
    def rank(tag, item):
        return digest((seed + "/" + tag + "/" + item).encode())

    by_family = sorted(cases, key=lambda item: (item["family"], rank("first", item["id"])))
    first = {case["id"]: (index + int(seed[-1], 16)) % 2 for index, case in enumerate(by_family)}
    order = sorted(words, key=lambda case: rank("order", case))
    rows = [[str(index + 1), case, arms[(first[case] + index) % 2]] for index in range(2) for case in order]
    return {"schema": 1, "study": study, "seed": seed, "candidate": candidate,
            "baseline": BASELINE if study == "dictation" else candidate,
            "corpus": file, "corpusSHA256": digest(raw), "referenceWords": words, "order": rows}


def encode(plan):
    return (json.dumps(plan, sort_keys=True, indent=2) + "\n").encode()


def prepare(folder, study, candidate, seed):
    plan = schedule(study, candidate, seed)
    folder.mkdir(mode=0o700, parents=True, exist_ok=False)
    data = encode(plan)
    with (folder / "plan.json").open("xb") as stream:
        stream.write(data)
    with (folder / "observations.csv").open("x", newline="", encoding="utf-8") as stream:
        w = csv.writer(stream)
        w.writerow(ORDER + FIELDS)
        w.writerows(row + [""] * len(FIELDS) for row in plan["order"])
    return digest(data)


def number(value, maximum=86_400_000):
    require(isinstance(value, str) and re.fullmatch(r"(?:0|[1-9][0-9]{0,7})", value)
            and int(value) <= maximum, "Enter only bounded, nonnegative whole numbers.")
    return int(value)


def summarize(rows, words):
    usable = [row["elapsedMs"] for row in rows if row["outcome"] == "usable"]
    # Unusable attempts occupy the slow end of the ranking. Never turn the
    # time spent before giving up into a faster time-to-usable observation.
    median = statistics.median(usable + [float("inf")] * (len(rows) - len(usable)))
    attribution = {field: sum(row[field] for row in rows) for field in CAUSAL}
    edits = sum(attribution.values())
    return {
        "attempts": len(rows), "outcomes": {v: sum(r["outcome"] == v for r in rows) for v in OUTCOMES},
        "medianToUsableMs": None if median == float("inf") else median,
        "medianCompletedOnlyMs": statistics.median(usable) if usable else None,
        "spentMs": {field: sum(r[field] for r in rows) for field in ("elapsedMs", "reviewMs", "recoveryMs")},
        "manualCorrections": edits, "correctionsByCause": attribution,
        "correctionsPer1000ReferenceWords": round(1000 * edits / words, 4),
        "medianTrust": statistics.median(r["trust"] for r in rows),
        "critical": sum(r["critical"] for r in rows), "retries": sum(r["retries"] for r in rows),
        "usableWithoutCorrection": sum(r["outcome"] == "usable" and not any(r[k] for k in CAUSAL) for r in rows)
    }


def score(folder, pinned):
    data = small_file(folder / "plan.json")
    require(digest(data) == pinned, "Plan digest changed.")
    plan = json.loads(data)
    expected = schedule(plan["study"], plan["candidate"], plan["seed"])
    require(encode(expected) == data, "Study plan, corpus or schedule changed.")
    arms = STUDIES[plan["study"]][2]
    observations = {arm: {} for arm in arms}
    raw = small_file(folder / "observations.csv")
    records = list(csv.reader(raw.decode("utf-8-sig").splitlines(), strict=True))
    require(len(records) == 1 + len(plan["order"]) and records[0] == list(ORDER + FIELDS),
            "Keep the exact columns and every scheduled attempt.")
    for values, row in zip(records[1:], plan["order"]):
        require(values[:len(ORDER)] == row and len(values) == len(ORDER + FIELDS),
                "Row changed, reordered or missing.")
        entry = dict(zip(FIELDS, values[len(ORDER):]))
        require(entry["outcome"] in OUTCOMES, "Every attempt requires a human outcome.")
        for field in FIELDS[1:]:
            entry[field] = number(entry[field], 86_400_000 if field.endswith("Ms") else 100_000)
        require(1 <= entry["trust"] <= 5 and entry["critical"] in (0, 1) and entry["elapsedMs"] > 0
                and entry["reviewMs"] + entry["recoveryMs"] <= entry["elapsedMs"]
                and (not entry["critical"] or entry["outcome"] != "usable"),
                "Invalid times, rating or critical outcome.")
        observations[row[2]][row[1]] = entry
    words = sum(plan["referenceWords"].values())
    result = {arm: summarize(list(observations[arm].values()), words) for arm in arms}
    a, b = (result[arm] for arm in arms)
    ta, tb = a["medianToUsableMs"], b["medianToUsableMs"]
    ea, eb = a["manualCorrections"], b["manualCorrections"]
    report = {"planSHA256": pinned, "observationsSHA256": digest(raw), "study": plan["study"],
              "baseline": plan["baseline"], "candidate": plan["candidate"], "pairs": len(plan["referenceWords"]),
              "referenceWordsPerArm": words, "arms": result, "decision": "human review required"}
    # Round one alternates the first arm. The two lists would have different
    # task orders if we paired by observation position instead of case ID.
    first, second = (observations[arm] for arm in arms)
    losses = sum(first[case]["outcome"] == "usable" and second[case]["outcome"] != "usable"
                 for case in plan["referenceWords"])
    report["pairsLosingUsableOutput"] = losses
    if plan["study"] == "dictation":
        comparable = not losses and not b["critical"]
        report["timeHalved"] = None if ta is None or tb is None else comparable and 2 * tb <= ta
        can_measure_edits = ea and a["outcomes"]["usable"] and b["outcomes"]["usable"]
        report["correctionsReduced80Percent"] = bool(comparable and 5 * eb <= ea) if can_measure_edits else None
    return report


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    init = commands.add_parser("prepare")
    init.add_argument("study", choices=STUDIES)
    init.add_argument("candidate")
    init.add_argument("folder", type=Path)
    evaluate = commands.add_parser("score")
    evaluate.add_argument("folder", type=Path)
    evaluate.add_argument("plan_sha256")
    options = parser.parse_args()
    if options.action == "prepare":
        print(prepare(options.folder, options.study, options.candidate, secrets.token_hex(16)))
    else:
        try:
            print(json.dumps(score(options.folder, options.plan_sha256), allow_nan=False, indent=2, sort_keys=True))
        except (csv.Error, UnicodeError, ValueError, KeyError, TypeError):
            raise SystemExit("Invalid study file.") from None
