"""Time the production hold-to-talk release through independent TextEdit readback."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import random
import shutil
import statistics
import subprocess
import tempfile

from freeze import require
from measure import TEXT, SEED, synthesize
from summarize import percentile

HERE = Path(__file__).resolve().parent
FILES = [HERE / "Release.swift"] + [HERE.parent / "ComposeTextEditSurfaceProbe" / (s + ".swift")
                                   for s in ("main", "Workflow", "WindowPressure")]
KEYS = ("pressToFirstFrame", "pressToHUDRequest", "captureStarted", "firstAudio", "signalToMeter",
        "drain", "recognition", "formatting", "posting", "finalCursorWait", "stopToCursor", "releaseToReadback")
SANDBOX = """(version 1)(allow default)(deny network-outbound (remote ip "*:*"))
(deny file-write* (subpath (param "REALHOME")))
(deny file-read* (subpath (string-append (param "REALHOME") "/Library/Application Support/Cadence")))"""


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def order():
    rng = random.Random(SEED)
    return [rng.sample(list(TEXT), len(TEXT)) for _ in range(100)]


def estimates(samples):
    result = {}
    for key in KEYS:
        values = [r[key] / 1e6 for r in samples if key in r]
        if not values:
            continue
        metrics = {"n": len(values), "missing": len(samples) - len(values),
                   "medianMs": round(statistics.median(values), 3), "p95Ms": round(percentile(values, 0.95), 3)}
        if len(values) == len(samples):
            # Every block contributes one observation for each clip. The same
            # resampled block indices keep the three conditions paired.
            rng = random.Random(SEED + 1)
            medians, tails = [], []
            for _ in range(5000):
                sample = rng.choices(values, k=len(values))
                medians.append(statistics.median(sample))
                tails.append(percentile(sample, .95))
            for name, distribution in (("median95", medians), ("p95_95", tails)):
                metrics[name] = [round(percentile(distribution, q), 3) for q in (.025, .975)]
        result[key] = metrics
    return result


def score(records, *, allow_incomplete_cleanup=False):
    # Keep a fully measured run available for diagnosis if the final
    # document check or cleanup failed. Never promote it to a clean exit.
    require(len(records) == 310, "Missing or extra records")
    closed = records[-1] == {"kind": "closed", "attempts": 303}
    require(closed or (allow_incomplete_cleanup and records[-1].get("kind") == "stopped"
                       and records[-1].get("at") == 303 and records[-1].get("stage") in ("settle", "cleanup")),
            "No complete, closed session")
    require([r["kind"] for r in records[:6]] == ["prepare", "unscored", "unscored", "unscored", "prime", "editor"],
            "Startup records missing")
    require(records[5]["target"] == "TextEdit", "Unexpected receiver")
    require([r["clip"] for r in records[1:4]] == list(TEXT) and
            all(r["exactWords"] is True for r in records[1:4]), "Incomplete priming")
    require(type(records[4].get("observedHandoff")) is bool, "Missing handoff result")
    expected = [(i, clip) for i, batch in enumerate([list(TEXT)] + order()) for clip in batch]
    rows = records[6:-1]
    require(len(rows) == len(expected), "Missing or unexpected attempt")
    for index, (r, (block, clip)) in enumerate(zip(rows, expected), 1):
        require(r["kind"] == "readback" and r["block"] == block and r["clip"] == clip and r["index"] == index,
                "Mismatched schedule")
        require(r["exactBytes"] is True and r["posts"] == 1 and type(r["exactWords"]) is bool, "Invalid readback")
        require(all(type(r.get(k)) is int and r[k] >= 0 for k in KEYS if k != "signalToMeter")
                and 0 < r["stopToCursor"] <= r["releaseToReadback"], "Invalid timing endpoint")
    summaries = {}
    for clip in TEXT:
        subset = [r for r in rows if r["block"] > 0 and r["clip"] == clip]
        require(len(subset) == 100, "Missing scored trials")
        quarters = []
        for offset in range(0, len(subset), 25):
            group = subset[offset:offset + 25]
            quarters.append({k: round(statistics.median(row[k] for row in group) / 1e6, 3)
                             for k in ("recognition", "posting", "finalCursorWait", "releaseToReadback")})
        summaries[clip] = {"observed": len(subset), "abstentions": 0, "deliveryFailures": 0,
                           "quarterMediansMs": quarters,
                           "wordMismatches": sum(not r["exactWords"] for r in subset),
                           "timings": estimates(subset)}
    return {"startup": records[:6], "editorPriming": rows[:3], "warm": summaries,
            "terminal": records[-1], "closedByRunner": closed}


def run(derived, output, live):
    os.umask(0o077)
    require(platform.machine() == "arm64", "Use the testable arm64 Debug product")
    output.mkdir(mode=0o700, exist_ok=False)
    product = derived / "Build/Products/Debug"
    binary = product / "Cadence Debug.app/Contents/MacOS"
    lib = binary / "Cadence Debug.debug.dylib"
    module = derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
    tool = output / "release-study"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-D", "CADENCE_STABLE_EDITOR_STUDY",
                    "-I", product, "-F", product / "PackageFrameworks", "-Xcc", "-fmodule-map-file=" + str(module),
                    "-Xlinker", "-rpath", "-Xlinker", binary, "-Xlinker", "-rpath", "-Xlinker",
                    product / "PackageFrameworks", *FILES, lib, "-o", tool], check=True)
    root = Path(tempfile.mkdtemp(prefix="cadence-endpoint-", dir="/private/tmp"))
    print("Private fixture", root.name, flush=True)
    for name in ("home", "tmp"):
        (root / name).mkdir()
    for rel in ("argmaxinc/whisperkit-coreml/openai_whisper-base.en", "openai/whisper-base.en"):
        source = Path.home() / "Library/Application Support/Cadence/WhisperKit/models" / rel
        require(source.is_dir() and source.resolve() == source and not any(p.is_symlink() for p in source.rglob("*")),
                "Missing or redirected local model")
        target = root / "cache/models" / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["/bin/cp", "-cR", source, target], check=True)
    hashes = {}
    for name, text in TEXT.items():
        synthesize(root, name, text)
        (root / f"{name}.txt").write_text(text)
        pcm = root / f"{name}.pcm"
        hashes[name] = {"sha256": sha(pcm), "frames": pcm.stat().st_size // 2}
    (root / "order.json").write_text(json.dumps(order()))
    plan = {"appSHA256": sha(lib), "orderSHA256": sha(root / "order.json"), "clips": hashes,
            "os": platform.mac_ver()[0], "arm64": True, "measure": live, "seed": SEED,
            "toolSHA256": sha(tool), "sources": {f.name: sha(f) for f in [*FILES, Path(__file__)]}}
    (output / "plan.json").write_text(json.dumps(plan, sort_keys=True, indent=2) + "\n")
    env = {"HOME": str(root / "home"), "CFFIXED_USER_HOME": str(root / "home"), "TMPDIR": str(root / "tmp") + "/",
           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CADENCE_ALLOW_TEXTEDIT_FOCUS": "1" if live else "0"}
    rows = output / "results.ndjson"
    records = []
    with rows.open("x") as stream:
        with subprocess.Popen(["/usr/bin/sandbox-exec", "-D", "REALHOME=" + str(Path.home()), "-p", SANDBOX,
                               tool.resolve(), lib, "measure" if live else "preflight"],
                              cwd=root, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, text=True) as child:
            try:
                for line in child.stdout:
                    if not line.startswith("@@release "):
                        continue
                    record = json.loads(line[10:])
                    records.append(record)
                    stream.write(json.dumps(record, sort_keys=True) + "\n")
                    stream.flush()
                    if record["kind"] != "readback" or record["index"] % 30 == 0:
                        print(record["kind"], record.get("index", ""), record.get("stage", ""), flush=True)
                require(child.wait(timeout=15) == 0, "Refused or interrupted. Keep the incomplete trial log.")
            except BaseException:
                if child.poll() is None:
                    child.terminate()
                raise
    require(plan["appSHA256"] == sha(lib) and plan["toolSHA256"] == sha(tool), "Changed binaries")
    if live:
        metrics = score(records)
        print({k: v["timings"]["releaseToReadback"] for k, v in metrics["warm"].items()})
        # Retire only this invocation's known data after the observer confirmed
        # closure and the control file is still intact. Retain any other edit.
        first, second = root / "Synthetic.txt", root / "Second/Synthetic.txt"
        require(not first.is_symlink() and not second.is_symlink() and
                second.read_bytes() == b"SYNTHETIC TextEdit document for Cadence insertion verification.\n"
                and first.read_bytes().startswith(second.read_bytes()), "Changed fixture, preserving for review")
    else:
        require(len(records) == 4 and all(r.get("exactWords", True) for r in records), "Preflight incomplete")
        metrics = {"startup": records}
    report = {"plan": plan, "resultsSHA256": sha(rows), **metrics}
    with (output / "summary.json").open("x") as f:
        json.dump(report, f, indent=2, sort_keys=True)
        f.write("\n")
    if not live:
        shutil.rmtree(root)
    else:
        # A foreground session can be interrupted. Never recursively delete a
        # directory that has been available to TextEdit or the operator.
        print("Retained private fixture after closing TextEdit", root.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived", type=lambda p: Path(p).resolve(strict=True))
    parser.add_argument("output", type=lambda p: Path(p).resolve())
    parser.add_argument("--measure", action="store_true")
    parser.add_argument("--allow-desktop-focus", action="store_true")
    args = parser.parse_args()
    require(args.measure == args.allow_desktop_focus, "Measurement requires explicit desktop focus")
    run(args.derived, args.output, args.measure)
