"""Measure one isolated signed Cadence process, with no live input or network service."""

import argparse
import csv
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import queue
import re
import shutil
import struct
import subprocess
import sys
import threading
import time
import uuid
import wave

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/ReferenceComparison"))
from freeze import MODEL, TOKENIZER, TOKENIZER_FILES, digest, require, speech_assets

SANDBOX = """
(version 1)
(allow default)
(deny network-outbound (remote ip "*:*"))
(deny file-write* (subpath (param "REALHOME")))
(deny file-read* (subpath (string-append (param "REALHOME") "/Library/Application Support/Cadence")))
"""
COUNTERS = ("cpu_ns", "footprint", "peak_footprint", "bytes_read", "bytes_written", "energy_nj")
PHASES = "idle start capture finish recovered restart recapture refinish rested done".split()


class Usage(ctypes.Structure):
    _fields_ = [(key, ctypes.c_uint64) for key in COUNTERS] + [("valid", ctypes.c_int)]


def observer(root):
    lib = root / "observer.dylib"
    subprocess.run(["xcrun", "clang", "-dynamiclib", "-x", "c", "-", "-o", lib,
                    "-I", ROOT / "tools/ReferenceComparison"], check=True,
                   input=b'#include "Usage.h"\nReferenceUse read_use(pid_t p){return referenceUsageFor(p);}\n')
    read = ctypes.CDLL(str(lib)).read_use
    read.restype = Usage
    read.argtypes = [ctypes.c_int]
    require(read(os.getpid()).valid, "No process counters")
    return read


def stage(cache, root):
    home, tmp = root / "home", root / "tmp"
    home.mkdir()
    tmp.mkdir()
    models = home / "Library/Application Support/Cadence/WhisperKit/models"
    cached = cache / "models"
    original = speech_assets(cached)
    (models / MODEL).parent.mkdir(parents=True)
    subprocess.run(["/bin/cp", "-cR", cached / MODEL, models / MODEL], check=True)
    (models / TOKENIZER).mkdir(parents=True)
    for filename in TOKENIZER_FILES:
        shutil.copyfile(cached / TOKENIZER / filename, models / TOKENIZER / filename)
    require(original == speech_assets(models), "Model copy mismatch")
    wav = ROOT / "docs/evidence/compose-example.wav"
    require(digest(wav) == "603ea882945af4fcf0715face9bc2e5ef864ac5679ed670d8e9a29f1766ea28c", "Wrong speech sample")
    with wave.open(str(wav), "rb") as stream:
        require(stream.getparams()[:4] == (1, 2, 16_000, 87_558), "Unexpected PCM format")
        pcm = stream.readframes(87_558)
    (root / "speech.pcm").write_bytes(pcm)
    cycle = b"".join(struct.pack("<f", x / 32768) for x, in struct.iter_unpack("<h", pcm))
    return home, tmp, original, cycle.ljust(8 * 16_000 * 4, b"\0")


def check_caf(path, cycle):
    """Parse the actual CAF, independent of AVFoundation, the app ledger and callbacks."""
    with path.open("rb") as f:
        require(f.read(8) == b"caff\0\1\0\0", "Invalid CAF")
        size = path.stat().st_size
        payload = None
        description = False
        while f.tell() < size:
            kind, length = struct.unpack(">4sq", f.read(12))
            require(0 <= length <= size - f.tell(), "Truncated CAF chunk")
            if kind == b"desc":
                require(length == 32 and not description, "Invalid format descriptor")
                rate, fmt, flags, packet, frames, channels, bits = struct.unpack(">d4sIIIII", f.read(length))
                require((rate, fmt, flags & 3, packet, frames, channels, bits)
                        == (16000, b"lpcm", 3, 4, 1, 1, 32), "Unexpected CAF format")
                description = True
            elif kind == b"data":
                require(payload is None and length >= 4, "Invalid CAF data")
                # CAFFile.h defines a UInt32 edit count before the samples.
                # AudioFileClose can increment it even for a new recording.
                edit_count, = struct.unpack(">I", f.read(4))
                payload = length - 4
                require(payload > 0 and payload % len(cycle) == 0, "Wrong audio length")
                for _ in range(payload // len(cycle)):
                    require(f.read(len(cycle)) == cycle, "Changed audio samples")
            else:
                f.seek(length, 1)
        require(description and payload is not None, "Missing audio")
        return {"frames": payload // 4, "bytes": size, "edit_count": edit_count, "pcm_exact": True}


def verify_recordings(data, cycle):
    notes = list((data / "MeetingNotes").glob("*.json"))
    require(len(notes) == 1 and not notes[0].is_symlink(), "Unexpected meeting inventory")
    saved = json.loads(notes[0].read_bytes())
    recordings = saved["audioRecordings"]
    by_name = {p.name: p for p in data.rglob("*.caf") if p.is_file() and not p.is_symlink()}
    require(len(recordings) == len(by_name) == 2
            and set(by_name) == {r["fileName"] for r in recordings}
            and len({r["id"] for r in recordings}) == 2, "Ambiguous saved recording")
    result = []
    for record in recordings:
        stats = check_caf(by_name[record["fileName"]], cycle)
        require(record["frameCount"] == stats["frames"] and record["state"] == "final"
                and not record.get("hasAudioWriteGap"), "Incomplete persisted recording")
        segments = [s for s in saved["transcriptSegments"] if s.get("recordingID") == record["id"]]
        require(segments and all(s.get("origin") == "final" and s["text"].strip() for s in segments),
                "Missing final transcription in the saved note")
        result.append({**stats, "saved_final_segments": len(segments)})
    return sorted(result, key=lambda item: -item["frames"])


def phases(stream, events):
    for line in stream:
        match = re.fullmatch(rb"CADENCE_LOAD ([a-z]+) ([0-9]+)\s*", line)
        if match:
            events.put((match.group(1).decode("ascii"), int(match.group(2))))
    events.put(None)


def network(pid, stop, results):
    # nettop emits just the header when the specified process has no IP flows.
    while not stop.is_set():
        try:
            sample = subprocess.run(["/usr/bin/nettop", "-x", "-n", "-P", "-p", str(pid),
                                     "-L", "1", "-J", "bytes_in,bytes_out"], capture_output=True,
                                    check=True, timeout=5, text=True)
            rows = list(csv.reader(sample.stdout.splitlines()))
            require(rows[0][1:3] == ["bytes_in", "bytes_out"], "Missing nettop header")
            incoming = outgoing = count = 0
            for row in rows[1:]:
                if not any(row):
                    continue
                require(row[0].endswith("." + str(pid)), "Unexpected network scope")
                incoming += int(row[1])
                outgoing += int(row[2])
                count += 1
            results.append((incoming, outgoing, count))
        except (subprocess.SubprocessError, IndexError, ValueError):
            results.append(None)
        stop.wait(3)


def observe(child, read, root, pilot, launched):
    events = queue.Queue()
    threading.Thread(target=phases, args=(child.stdout, events), daemon=True).start()
    stop = threading.Event()
    net = []
    observer_thread = threading.Thread(target=network, args=(child.pid, stop, net), daemon=True)
    observer_thread.start()
    index, state = 0, "launch"
    samples = [{"phase": state, "elapsed_ns": 0, **dict.fromkeys(COUNTERS, 0)}]
    deadline = time.monotonic() + (180 if pilot else 1300)
    try:
        with (root / "samples.ndjson").open("x") as log:
            while time.monotonic() < deadline:
                try:
                    event = events.get(timeout=.25)
                except queue.Empty:
                    event = ()
                require(event is not None, "App exited before completion")
                if event:
                    state, value = event
                    print("phase", state, value, flush=True)
                    require(state == PHASES[index], "Unexpected phase after " + PHASES[max(index-1, 0)])
                    index += 1
                current = read(child.pid)
                require(current.valid, "Process counters unavailable")
                record = {"phase": state, "elapsed_ns": time.monotonic_ns() - launched,
                          **{key: getattr(current, key) for key in COUNTERS}}
                if event:
                    record["count"] = value
                log.write(json.dumps(record) + "\n")
                log.flush()
                samples.append(record)
                if state == "done":
                    break
        require(index == len(PHASES), "Incomplete phases")
        require(child.wait(timeout=15) == 0, "App did not finish cleanly")
    finally:
        stop.set()
        observer_thread.join(timeout=6)
    require(net and all(value is not None for value in net), "Invalid network observations")
    require(all(row[0] == row[1] == 0 for row in net), "IP traffic observed")
    return samples, {"snapshots": len(net), "process_rows": sum(row[2] for row in net),
                     "observed_in": 0, "observed_out": 0, "outbound_ip_denied": True}


def summarize(samples, pilot):
    markers = {r["phase"]: i for i, r in enumerate(samples) if "count" in r}
    require(list(markers) == PHASES, "Missing phase")
    starts = {"launch": 0, **markers}
    for phase in ("capture", "recapture"):
        require(samples[starts[phase]]["count"] == 3, "Missing contention evidence")
    require(samples[starts["recovered"]]["count"] == (8 if pilot else 600) * 16_000
            and samples[starts["rested"]]["count"] == 8 * 16_000, "Incorrect final counts")
    if not pilot:
        require(samples[starts["finish"]]["count"] > 0, "No live segments")

    def interval(i, j):
        first, last = samples[i], samples[j]
        delta = {key: last[key] - first[key] for key in
                 ("elapsed_ns", "cpu_ns", "energy_nj", "bytes_read", "bytes_written")}
        require(min(delta.values()) >= 0 and delta["elapsed_ns"] > 0, "Nonmonotone counters")
        return {**delta, "end_footprint": last["footprint"], "peak_footprint": last["peak_footprint"],
                "max_sampled_footprint": max(r["footprint"] for r in samples[i:j+1]),
                "cpu_percent_one_core": round(100 * delta["cpu_ns"] / delta["elapsed_ns"], 4)}

    stats = {phase: interval(first, last)
             for (phase, first), last in zip(starts.items(), markers.values())}
    stats["meeting"] = interval(starts["start"], starts["recovered"])
    stats["recovery_meeting"] = interval(starts["restart"], starts["rested"])
    stats["overall"] = interval(0, starts["done"])
    if not pilot:
        for phase, following in [("idle", "start"), ("recovered", "restart"), ("rested", "done")]:
            j = starts[following]
            cutoff = samples[j]["elapsed_ns"] - 30_000_000_000
            i = max(k for k in range(starts[phase], j) if samples[k]["elapsed_ns"] <= cutoff)
            stats[phase + "_tail"] = interval(i, j)
        start, end = starts["capture"], starts["finish"]
        split = next(i for i in range(start, end)
                     if samples[i]["elapsed_ns"] >= samples[start]["elapsed_ns"] + 60_000_000_000)
        stats["capture_first_minute"] = interval(start, split)
        stats["capture_after_minute"] = interval(split, end)
    return stats, {phase: samples[i]["count"] for phase, i in markers.items()}


def run(derived, cache, output, pilot):
    os.umask(0o077)
    require(not output.exists() and output.parent.is_dir(), "Use a fresh report path")
    app = derived / "Build/Products/Debug/Cadence Debug.app"
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    signature = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", app],
                               capture_output=True, check=True, text=True)
    require("\nAuthority=Apple Development:" in signature.stderr, "Expected an Apple Development signature")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == "com.darshshah.Cadence.debug"
            and info["CFBundleExecutable"] == "Cadence Debug", "Unexpected app")
    revision = info["CadenceSourceCommit"]
    require(re.fullmatch(r"[0-9a-f]{40}", revision), "Missing source identity")
    subprocess.run(["git", "diff", "--exit-code", "--quiet", revision, "--", "Cadence", "project.yml"],
                   check=True, cwd=ROOT)
    binary = app / "Contents/MacOS/Cadence Debug"
    token = str(uuid.uuid4()).upper()
    root = Path("/private/tmp") / ("cadence-meeting-load-" + token)
    root.mkdir(mode=0o700)
    print("Private study", root.name, flush=True)
    read = observer(root)
    home, tmp, assets, cycle = stage(cache, root)
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp) + "/",
           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CADENCE_GRANOLA_ENABLED": "1"}
    command = ["/usr/bin/sandbox-exec", "-D", "REALHOME=" + str(Path.home()), "-p", SANDBOX, binary,
               "--scribe-fixture", "settings", "--recording-journey", token, "--meeting-review",
               "--synthetic-meeting-load"] + (["--load-pilot"] if pilot else [])
    launched = time.monotonic_ns()
    with (root / "diagnostics.log").open("xb") as err:
        with subprocess.Popen(command, cwd=root, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=err) as child:
            try:
                samples, net = observe(child, read, root, pilot, launched)
            finally:
                if child.poll() is None:
                    child.terminate()
                    try:
                        child.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        child.wait()
                print("exit", child.returncode, flush=True)
    stats, counts = summarize(samples, pilot)
    data = tmp / "CadenceRecordingChecks" / token
    files = verify_recordings(data, cycle)
    require([f["frames"] for f in files] == [(8 if pilot else 600) * 16_000, 128_000], "Missing recordings")
    require(net["snapshots"] >= (3 if pilot else 120), "Incomplete network observations")
    caches = home / "Library/Caches"
    require(not caches.is_symlink(), "Linked cache")
    report = {"schema": 1, "app_commit": revision, "pilot": pilot, "assets": assets,
              "app_library_sha256": digest(binary.with_name("Cadence Debug.debug.dylib")),
              "files": files, "network": net, "samples": len(samples), "events": counts, "intervals": stats,
              "storage_bytes": sum(p.stat().st_size for p in data.rglob("*") if p.is_file() and not p.is_symlink()),
              "home_cache_bytes": sum(p.stat().st_size for p in caches.rglob("*") if p.is_file() and not p.is_symlink()),
              "billing": {"route": "local_whisperkit", "provider_fee_per_recording_usd": 0},
              "raw_samples_sha256": digest(root / "samples.ndjson")}
    with output.open("x") as handle:
        json.dump(report, handle, indent=2, sort_keys=True)
        handle.write("\n")
    print("Verified", len(files), "recordings,", len(samples), "samples,", net["snapshots"], "IP observations")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--derived", type=Path, required=True)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pilot", action="store_true")
    args = parser.parse_args()
    run(args.derived.resolve(), args.cache.resolve(), args.output.resolve(), args.pilot)
