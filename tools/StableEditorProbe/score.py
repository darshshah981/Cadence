"""Fail closed on missing, inconsistent, reordered or duplicated live observations."""
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import re
import sys

BLOCKS = {
    "textedit": [("native", 1, 400)],
    "chrome": [("input", 401, 500), ("textarea", 501, 600), ("editable", 601, 700)],
    "chrome-beta": [("input", 701, 800), ("textarea", 801, 900), ("editable", 901, 1000)],
}
ROW = re.compile(r"trial=([1-9]\d*) role=([a-z]+) outcome=(exact|abstained|uncertain|missing) "
                 r"stage=(prepare|capture|delivery) attempts=([01]) accepted=(true|false) "
                 r"readback_ns=(\d+) reason=([A-Za-z]{1,60})")


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def interval(success, total):
    # Two-sided Wilson score interval, a scale illustration for correlated observations.
    z = 1.959963984540054
    p = success / total
    width = z * math.sqrt((p * (1 - p) + z * z / (4 * total)) / total)
    denominator = 1 + z * z / total
    return [round(max(0, min(1, (p + z * z / (2 * total) + sign * width) / denominator)), 7)
            for sign in (-1, 1)]


def score_app(app, text):
    lines = text.splitlines()
    expected = [(role, trial) for role, start, end in BLOCKS[app] for trial in range(start, end + 1)]
    require([line for line in lines if line.startswith("study=")] == ["study=complete"], "Incomplete run")
    cleanup = "documents" if app == "textedit" else "profile"
    fields = 2 if app == "textedit" else 5
    require(lines.count(f"closed_own_process=true disposable_{cleanup}_removed=true") == 1, "Missing cleanup")
    require(lines.count(f"checked_fields={fields} sibling_unchanged=true") == 1, "Missing sibling readback")
    rows = []
    for line in lines:
        if not line.startswith("trial="):
            continue
        match = ROW.fullmatch(line)
        require(match is not None, "Missing or invalid trial fields")
        trial, role, outcome, stage, attempts, accepted, ns, reason = match.groups()
        trial, attempts, ns = int(trial), int(attempts), int(ns)
        require(len(rows) < len(expected) and (role, trial) == expected[len(rows)], "Unexpected trial or role")
        require(0 <= ns < 2**64, "Invalid readback time")
        if outcome == "exact":
            require((stage, attempts, accepted, reason) == ("delivery", 1, "true", "none") and ns > 0,
                    "Success without a confirmed first delivery")
        elif outcome == "uncertain":
            require(attempts == 1 and accepted == "false" and ns > 0 and reason != "none", "Invalid uncertainty")
        elif outcome == "abstained":
            require(attempts == 0 and accepted == "false" and ns == 0 and reason != "none", "Invalid abstention")
        else:
            require(attempts == 1 and ns == 0, "Invalid missing delivery")
        rows.append([trial, role, outcome, stage, attempts, accepted == "true", ns, reason])
    require(len(rows) == len(expected), "Lost trials")
    blocks = []
    for role, start, end in BLOCKS[app]:
        block = [r for r in rows if r[1] == role]
        count = end - start + 1
        success = sum(r[2] == "exact" for r in block)
        require(lines.count(f"block={role} count={count} exact={success} settled=true") == 1, "Inconsistent block")
        blocks.append({"role": role, "first": start, "last": end, "exact": success, "attempted": count})
    require(sum(line.startswith("block=") for line in lines) == len(blocks), "Extra block")
    counts = Counter(r[2] for r in rows)
    return {"blocks": blocks, "outcomes": dict(counts), "nonexact": [r for r in rows if r[2] != "exact"],
            "trials": len(rows), "wilson95": interval(counts["exact"], len(rows)),
            "rowsSHA256": hashlib.sha256(json.dumps(rows, separators=(",", ":")).encode()).hexdigest(),
            "readbackNanoseconds": [r[6] for r in rows]}


def score(logs):
    require(set(logs) == set(BLOCKS), "All three applications required")
    apps = {app: score_app(app, logs[app]) for app in BLOCKS}
    exact = sum(a["outcomes"].get("exact", 0) for a in apps.values())
    return {"schemaVersion": 1, "applications": apps, "verifiedFirstAttempts": exact, "observations": 1000,
            "wilson95": interval(exact, 1000), "metTarget": exact >= 999}


if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit("Usage: score.py textedit.log chrome.log chrome-beta.log")
    result = score({app: Path(path).read_text() for app, path in zip(BLOCKS, sys.argv[1:])})
    print(json.dumps(result, indent=2, sort_keys=True))
    if not result["metTarget"]:
        raise SystemExit(1)
