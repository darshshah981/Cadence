"""Measure only the nonactivating test HUD. No image, speech or key logging."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import random
import shutil
from statistics import median
import subprocess
import tempfile
import uuid

HERE = Path(__file__).resolve().parent
FIXTURES = HERE.parents[1] / "CadenceTests/DictationFixtureServices.swift"
RULES = """(version 1)(allow default)(deny network-outbound (remote ip "*:*"))
(deny file-write* (subpath (param "REALHOME")))
(deny file-read* (subpath (string-append (param "REALHOME") "/Library/Application Support/Cadence"))
(subpath (string-append (param "REALHOME") "/Documents"))
(subpath (string-append (param "REALHOME") "/Desktop")))"""


def check(condition, message):
    if not condition:
        raise ValueError(message)


def sha(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def percentile(values, q):
    return sorted(values)[math.ceil(len(values) * q) - 1]


def estimate(values):
    if not values:
        return {"observed": 0, "misses": 100}
    check(all(0 <= t < 10000 and math.isfinite(t) for t in values), "Timing")
    result = {"observed": len(values), "misses": 100 - len(values),
              "median": round(median(values), 3), "p95": round(percentile(values, .95), 3),
              "maximum": round(max(values), 3)}
    if len(values) == 100:
        rng = random.Random(20261226)
        center, tail = [], []
        for _ in range(5000):
            sample = sorted(rng.choices(values, k=len(values)))
            center.append(median(sample))
            tail.append(sample[94])
        for key, samples in (("median95", center), ("p95_95", tail)):
            result[key] = [round(percentile(samples, q), 3) for q in (.025, .975)]
    return result


def score(records):
    check(len(records) == 103, "Need three initial starts and 100 warm pairs")
    observations = []
    quiet = records[0]["settled"]
    backlog = "blockedSince" in records[0]
    display = {k: records[0][k] for k in ("builtIn", "backingScale") if k in records[0]}
    check(not display or (type(display.get("builtIn")) is bool and
          type(display.get("backingScale")) in (int, float) and 0 < display["backingScale"] <= 4),
          "Invalid display metadata")
    for i, row in enumerate(records):
        start, level, hz, refresh = row["start"], row["level"], row["maxHz"], row["refresh"]
        check(row["index"] == i and 0 < hz == records[0]["maxHz"] and
              start + 0.850 < level <= row["received"] < level + 0.29, "Unsettled or unordered")
        check(i == 0 or records[i - 1]["level"] < start, "Nonmonotonic trial")
        check(backlog == ("blockedSince" in row), "Mixed loads")
        check({k: row[k] for k in ("builtIn", "backingScale") if k in row} == display,
              "Display changed between trials")
        if backlog:
            check(start < row["blockedSince"] <= level and level + .25 <= row["blockedThrough"]
                  and row["queuedFrames"] == 16384, "Recognizer was not backlogged")
            if "waveform" in row:
                check(row["waveform"]["at"] <= row["blockedThrough"], "Unblocked before response")
        check(len(refresh) >= 3 and refresh[0] <= start + .05 and refresh[-1] > level + .15 and
              all(a < b for a, b in zip(refresh, refresh[1:])), "Missing refresh observations")
        idle, base = row["idle"], row["settled"]
        check(idle["at"] <= start and start < base["at"] <= level and
              base["width"] == quiet["width"] and base["width"] >= 2 * idle["width"] > 0 and
              abs(quiet["contrast"] - base["contrast"]) <= 2 and abs(quiet["ink"] - base["ink"]) <= 4,
              "Unstable baseline")
        cadence = [b - a for a, b in zip(refresh, refresh[1:]) if b > level - .15 and a < level + .15]
        check(cadence and min(cadence) > 0, "Missing local cadence")
        duration = median(cadence)
        obs = {"trial": i, "periodMs": 1000 * duration, "maxRefreshGapMs": max(cadence) * 1000,
               "levelToStateMs": (row["received"] - level) * 1000}
        if "acknowledgement" in row:
            ack = row["acknowledgement"]
            check(start <= ack["at"] <= level and ack["width"] >= idle["width"] + 4 and
                  ack["ink"] >= idle["ink"] + 100, "False confirmation")
            obs["acknowledgementMs"] = (ack["at"] - start) * 1000
        if "firstDraw" in row:
            draw = row["firstDraw"]
            check(row["received"] <= draw <= level + .3, "Unattributed canvas draw")
            obs["stateToDrawMs"] = (draw - row["received"]) * 1000
            obs["levelToDrawMs"] = (draw - level) * 1000
        if "waveform" in row:
            wave = row["waveform"]
            check(row["received"] <= wave["at"] <= level + .3 and wave["width"] == base["width"] and
                  abs(wave["ink"] - base["ink"]) <= 4 and wave["contrast"] >= base["contrast"] + 12,
                  "Unattributed meter")
            if "firstDraw" in row:
                check(wave["at"] >= row["firstDraw"], "Presentation before first draw")
                obs["drawToDisplayMs"] = (wave["at"] - row["firstDraw"]) * 1000
            delta = wave["at"] - level
            obs["levelToDisplayMs"] = delta * 1000
            obs["levelToDisplayPeriods"] = delta / duration
            obs["interveningRefreshes"] = sum(level < t <= wave["at"] for t in refresh)
        observations.append(obs)
    warm = observations[3:]
    metrics = {k: estimate([r[k] for r in warm if k in r]) for k in (
        "acknowledgementMs", "levelToStateMs", "levelToDisplayMs", "levelToDisplayPeriods",
        "periodMs", "maxRefreshGapMs", "interveningRefreshes")}
    if any("firstDraw" in r for r in records):
        for k in ("levelToDrawMs", "stateToDrawMs", "drawToDisplayMs"):
            metrics[k] = estimate([r[k] for r in warm if k in r])
    return {**display, "initial": observations[:3], "warm": metrics, "warmPairs": len(warm), "maxHz": hz,
            "lateOrMissingAcknowledgements": sum(r.get("acknowledgementMs", math.inf) > 50 for r in warm),
            "lateOrMissingWaveforms": sum(r.get("levelToDisplayPeriods", math.inf) > 2 for r in warm),
            "abstentions": 0, "deliveryAttempts": 0, "recognizerBacklog": backlog}


def report(reader, output, inputs):
    records = list(map(json.loads, reader.read_text().splitlines()))
    result = {"inputs": inputs, "dataSHA256": sha(reader), "analysisSHA256": sha(Path(__file__)), **score(records)}
    with output.open("x") as out:
        json.dump(result, out, indent=2, sort_keys=True)
        out.write("\n")
    print("Warm pairs", result["warmPairs"], "late/absent acknowledgement, waveform",
          result["lateOrMissingAcknowledgements"], result["lateOrMissingWaveforms"])
    for key in ("acknowledgementMs", "levelToDisplayMs", "levelToDisplayPeriods"):
        print(key, result["warm"][key])


def run(derived, output, pilot, backlog):
    os.umask(0o077)
    output.mkdir(mode=0o700, exist_ok=False)
    products = derived / "Build/Products/Debug"
    app = products / "Cadence Debug.app/Contents"
    library = app / "MacOS/Cadence Debug.debug.dylib"
    catalog = app / "Resources/Assets.car"
    modules = derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
    files = [library, HERE / "Display.swift", FIXTURES, catalog]
    before = {p.name: sha(p) for p in files}
    data = output / "frames.ndjson"
    with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="cadence-display-") as folder:
        root = Path(folder)
        bundle = root / "Display.app/Contents"
        tool = bundle / "MacOS/Display"
        for directory in (root / "home", root / "tmp", bundle / "Resources", tool.parent):
            directory.mkdir(parents=True)
        (bundle / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "local.cadence.display." + uuid.uuid4().hex,
            "CFBundleExecutable": "Display", "CFBundlePackageType": "APPL", "LSUIElement": True}))
        shutil.copyfile(catalog, bundle / "Resources/Assets.car")
        subprocess.run(["xcrun", "swiftc", "-O", "-parse-as-library", "-swift-version", "5",
                        "-I", products, "-F", products / "PackageFrameworks", "-Xcc", "-fmodule-map-file=" + str(modules),
                        "-Xlinker", "-rpath", "-Xlinker", app / "MacOS", "-Xlinker", "-rpath", "-Xlinker",
                        products / "PackageFrameworks", HERE / "Display.swift", FIXTURES, library, "-o", tool], check=True)
        inputs = {**before, "macOS": platform.mac_ver()[0], "architecture": platform.machine()}
        (output / "inputs.json").write_text(json.dumps(inputs, indent=2, sort_keys=True) + "\n")
        env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(root / "home"),
               "CFFIXED_USER_HOME": str(root / "home"), "TMPDIR": str(root / "tmp") + "/"}
        with data.open("xb") as stream:
            subprocess.run(["/usr/bin/sandbox-exec", "-D", "REALHOME=" + str(Path.home()), "-p", RULES,
                            tool, "--pilot" if pilot else ("--backlog" if backlog else "--measure")], env=env, stdout=stream, cwd=root,
                           timeout=300, check=True)
        check(before == {p.name: sha(p) for p in files}, "Changed input")
    if not pilot:
        report(data, output / "report.json", inputs)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived", type=lambda p: Path(p).resolve(strict=True))
    parser.add_argument("output", type=lambda p: Path(p).absolute())
    parser.add_argument("--allow-own-panel", action="store_true", required=True)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--pilot", action="store_true", help="Three unscored diagnostic starts")
    mode.add_argument("--backlog", action="store_true", help="Block recognition and queue one second of extra audio")
    args = parser.parse_args()
    run(args.derived, args.output, args.pilot, args.backlog)
