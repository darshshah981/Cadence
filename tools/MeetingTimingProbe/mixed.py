"""Measure public recorded voices through Cadence's private meeting path."""
from array import array
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import random
import subprocess
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
SOURCES = {
    "ted_60.m4a": "58a3d7272a7930e839ddb80c6c7f16da3c879455259285a05f31295f797643e2",
    "jfk.wav": "59dfb9a4acb36fe2a2affc14bacbee2920ff435cb13cc314a08c13f66ba7860e",
}
# Source file index, beginning and end in centiseconds, development anchor.
# Bounds are fixed before measuring, independent of the resulting citations.
CUTS = [(0, 0, 726, "government"), (1, 0, 309, "americans"),
        (0, 726, 1136, "student"), (1, 309, 1100, "country"),
        (0, 1136, 2021, "slowly"), (0, 3890, 4348, "thesis"), (0, 4860, 5571, "project")]
RATE = 16_000
RULES = """(version 1)(allow default)(deny network-outbound (remote ip "*:*"))
(deny file-write* (subpath (param "REALHOME")))
(deny file-read* (subpath (string-append (param "REALHOME") "/Library/Application Support/Cadence")))"""


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def render(path, route, sources):
    # Keep the first and last edges in silence. Only different voices overlap.
    mix, anchors = [], []
    last_voice = None
    overlap_frames = 0
    for voice, start, end, token in CUTS:
        take = sources[voice][start * 160:end * 160]
        require(len(take) == (end - start) * 160, "Source excerpt was cut short")
        scale = 12000 / max(map(abs, take))
        speech = [v * scale for v in take]
        edges = [i for i, v in enumerate(speech) if abs(v) > 328]
        require(edges, "No speech")
        if route != "spaced" and last_voice is not None and last_voice != voice:
            begin = len(mix) - 20_000
            overlap_frames += 20_000
        else:
            begin = len(mix) + RATE * 3
        mix.extend([0.0] * (begin + len(speech) - len(mix)))
        for i, value in enumerate(speech):
            mix[begin + i] += value
        anchors.append({"token": token, "start": begin + edges[0], "end": begin + edges[-1] + 1})
        last_voice = voice
    mix.extend([0.0] * (RATE * 3))
    if route == "noise":
        rng = random.Random(413117)
        level = math.sqrt(sum(x * x for x in mix) / len(mix)) / 10 ** (12 / 20)
        mix = [v + rng.gauss(0, level) for v in mix]
    scale = min(1, 32766 / max(map(abs, mix)))
    pcm = array("h", (round(v * scale) for v in mix)).tobytes()
    (path / (route + ".pcm")).write_bytes(pcm)
    (path / (route + ".json")).write_text(json.dumps(anchors))
    return {"frames": len(mix), "pcmSHA256": sha(pcm), "overlapFrames": overlap_frames,
            "targetSNRdB": 12 if route == "noise" else None}


def run(derived, package, output):
    os.umask(0o077)
    require(not output.exists() and not output.is_symlink(), "Choose a fresh report path")
    require(sys.byteorder == "little" and array("h").itemsize == 2, "Expected little-endian PCM")
    product = derived / "Build/Products/Debug"
    macos = product / "Cadence Debug.app/Contents/MacOS"
    library = macos / "Cadence Debug.debug.dylib"
    before = sha(library.read_bytes())
    source = HERE / "MixedSpeech.swift"
    inputs = []
    for file, expected in SOURCES.items():
        clip = package / "Tests/WhisperKitTests/Resources" / file
        require(not clip.is_symlink() and sha(clip.read_bytes()) == expected, "Unrecognized reference recording")
        pcm = subprocess.check_output(["ffmpeg", "-nostdin", "-v", "error", "-i", clip,
                                       "-ar", "16000", "-ac", "1", "-f", "s16le", "-"], timeout=30)
        inputs.append(array("h", pcm))
    with TemporaryDirectory(prefix="cadence-mixed-", dir="/private/tmp") as work:
        root = Path(work)
        for name in ["home", "tmp", "audio"]:
            (root / name).mkdir()
        for rel in ["argmaxinc/whisperkit-coreml/openai_whisper-base.en", "openai/whisper-base.en"]:
            model = Path.home() / "Library/Application Support/Cadence/WhisperKit/models" / rel
            require(model.is_dir() and model.resolve() == model and not any(p.is_symlink() for p in model.rglob("*")),
                    "Expected cached model and tokenizer without symbolic links")
            target = root / "cache/models" / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(["/bin/cp", "-cR", model, target], check=True)
        plan = {route: render(root, route, inputs) for route in ["spaced", "overlap", "noise"]}
        probe = root / "probe"
        module = derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                        "-I", product, "-F", product / "PackageFrameworks", "-Xcc", "-fmodule-map-file=" + str(module),
                        "-Xlinker", "-rpath", "-Xlinker", macos, "-Xlinker", "-rpath",
                        "-Xlinker", product / "PackageFrameworks", source, library, "-o", probe], check=True)
        subprocess.run(["/usr/bin/sandbox-exec", "-D", "REALHOME=" + str(Path.home()), "-p", RULES, probe],
                       cwd=root, check=True, timeout=300, stdin=subprocess.DEVNULL, env={
                           "HOME": str(root / "home"), "CFFIXED_USER_HOME": str(root / "home"),
                           "TMPDIR": str(root / "tmp") + "/", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"})
        rows = json.loads((root / "measured.json").read_bytes())
        require(sha(library.read_bytes()) == before and [r["route"] for r in rows] == list(plan),
                "Changed library or run order")
        for run in rows:
            route = run["route"]
            all_anchors = json.loads((root / (route + ".json")).read_bytes())
            require(run["frameCount"] == plan[route]["frames"] and len(run["observations"]) == len(CUTS),
                    "Incomplete recording")
            for i, (row, anchor) in enumerate(zip(run["observations"], all_anchors)):
                require(row["slot"] == i and all(row[k] == anchor[k] for k in ["start", "end"]),
                        "Mismatched reference interval")
                covered = (row["matches"] == 1 and row["firstFrame"] <= row["start"] < row["end"] <= row["endFrame"]
                           and row["displayedStart"] * RATE <= row["firstFrame"]
                           and row["endFrame"] <= row["displayedEnd"] * RATE)
                require(covered == row["coversSource"], "Inconsistent coverage")
        report = {"schema": 1, "librarySHA256": before, "sourceSHA256": sha(source.read_bytes()),
                  "driverSHA256": sha(Path(__file__).read_bytes()), "os": platform.mac_ver()[0],
                  "machine": platform.machine(), "sourceDigests": SOURCES, "sampleRate": RATE, "mixes": plan,
                  "runs": rows, "humanLocationTime": None}
        with output.open("x") as file:
            json.dump(report, file, indent=2, sort_keys=True)
            file.write("\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived", type=Path)
    parser.add_argument("package", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.derived.resolve(strict=True), args.package.resolve(strict=True), args.output)
