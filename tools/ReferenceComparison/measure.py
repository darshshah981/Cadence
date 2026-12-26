"""Measure two local speech libraries with identical synthetic PCM and a private AppKit sink."""

import argparse
import contextlib
import hashlib
import json
import os
from pathlib import Path
import random
import select
import subprocess
import sys
import time

from freeze import (LIBRARY, MODEL, TOKENIZER, TOKENIZER_FILES, digest, freeze, require, speech_assets)

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ComposeTextEditSurfaceProbe"))
from workflow import synthesize  # noqa: E402

SIDES = ("baseline", "candidate")
SEED = 20261226
TEXT = {
    "ordinary": "Please move the design review to Thursday afternoon and send the updated notes.",
    "correction": "Schedule the meeting for Monday morning. Actually, make that Wednesday afternoon.",
    "long": ("Before the project review, please collect the draft agenda and the latest notes from the team. "
             "The delivery date is still provisional. Wait for written approval before sending the final "
             "schedule to the customer. We can check the remaining details together on Thursday afternoon."),
}
SANDBOX = """
(version 1)
(allow default)
(deny network-outbound (remote ip "*:*"))
(deny file-read* file-write*
    (subpath (param "CACHE"))
    (subpath (string-append (param "REALHOME") "/.cache/huggingface"))
    (subpath (string-append (param "REALHOME") "/.huggingface")))
(deny file-write* (subpath (param "REALHOME")))
"""
CACHE = Path("Library/Application Support/Cadence/WhisperKit/models")


def schedule(pairs):
    rng = random.Random(SEED)
    blocks = []
    for _ in range(pairs // 2):
        block = [[name, first] for name in TEXT for first in SIDES]
        rng.shuffle(block)
        blocks.extend(block)
    return blocks


def encode(value):
    return (json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n").encode()


def synthesize_clips(folder):
    folder.mkdir()
    clips = {}
    for name, text in TEXT.items():
        synthesize(folder, name, text)
        (folder / (name + ".txt")).write_text(text)
        source = folder / (name + ".pcm")
        seconds = source.stat().st_size / 32_000
        require(10 < seconds <= 30 if name == "long" else 3 <= seconds <= 10,
                "Unexpected clip duration for " + name)
        clips[name] = {"pcm_sha256": digest(source), "seconds": seconds,
                       "reference_sha256": hashlib.sha256(text.encode()).hexdigest()}
    return clips


def copy_assets(home, expected):
    # Copy the pinned inputs only. Exclude the user's entire hub metadata cache.
    source = Path.home() / CACHE
    target = home / CACHE
    (target / MODEL).parent.mkdir(parents=True)
    (target / TOKENIZER).mkdir(parents=True)
    subprocess.run(["/bin/cp", "-cR", source / MODEL, target / MODEL], check=True)
    for name in TOKENIZER_FILES:
        subprocess.run(["/bin/cp", "-c", source / TOKENIZER / name, target / TOKENIZER / name], check=True)
    require(speech_assets(target) == expected, "Staging changed the model")
    return target


class Worker:
    def __init__(self, side, root, folder, binaries, plan):
        self.side = side
        self.own = folder / side
        self.own.mkdir()
        self.home = self.own / "home"
        self.temp = self.own / "tmp"
        self.temp.mkdir()
        self.process = None
        self.pending = b""
        self.assets = copy_assets(self.home, plan["environment"]["speech"]["assets"])
        self.command = ["/usr/bin/sandbox-exec", "-D", "CACHE=" + str(Path.home() / CACHE),
                        "-D", "REALHOME=" + str(Path.home()), "-p", SANDBOX,
                        str(binaries / side), str(root / ("reference-" + side) / LIBRARY),
                        str(folder / "clips"), str(self.home)]
        self.env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(self.home),
                    "CFFIXED_USER_HOME": str(self.home), "TMPDIR": str(self.temp) + "/",
                    "HF_HOME": str(self.home), "HF_HUB_DISABLE_IMPLICIT_TOKEN": "1", "HF_HUB_OFFLINE": "1"}

    def start(self):
        self.process = subprocess.Popen(self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, cwd=self.own, env=self.env, bufsize=0)
        return self.read()

    def read(self):
        end = time.monotonic() + 90
        while True:
            while b"\n" not in self.pending:
                timeout = end - time.monotonic()
                require(timeout > 0 and select.select([self.process.stdout], [], [], timeout)[0],
                        self.side + " worker timed out")
                chunk = os.read(self.process.stdout.fileno(), 65536)
                require(chunk, self.side + " worker closed before a result")
                self.pending += chunk
                require(len(self.pending) <= 2_000_000, "Unexpected worker output")
            line, self.pending = self.pending.split(b"\n", 1)
            if line.startswith(b"@@ref "):
                message = json.loads(line[6:])
                if message.get("outcome") == "refused":
                    raise RuntimeError(self.side + " refused at " + message["stage"] +
                                       " code " + str(message.get("code", "-")))
                return message

    def ask(self, command):
        self.process.stdin.write((command + "\n").encode())
        return self.read()

    def close(self, error_type, error, traceback):
        process = self.process
        if process is None:
            return
        if process.poll() is None:
            try:
                process.stdin.write(b"stop\n")
                process.wait(timeout=4)
            except (BrokenPipeError, subprocess.TimeoutExpired):
                process.kill()
                process.wait()
        process.stdin.close()
        process.stdout.close()
        if error_type is None:
            require(process.returncode == 0, self.side + " worker exited abnormally")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("record", type=Path)
    parser.add_argument("binaries", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--pilot", action="store_true", help="Two pairs per clip for setup only")
    args = parser.parse_args()
    os.umask(0o077)
    root, folder, binaries = (path.resolve() for path in (args.root, args.output, args.binaries))
    require(Path("/private/tmp") in root.parents and root in folder.parents and root in binaries.parents,
            "Use a new private working directory under /private/tmp")
    folder.mkdir(mode=0o700)
    record = json.loads(args.record.read_bytes())
    pin = record["candidate"]["commit"]
    require(freeze(root, pin, Path.home() / CACHE) == record, "Initial environment mismatch")
    clips = synthesize_clips(folder / "clips")
    pairs = 2 if args.pilot else 100
    tasks = schedule(pairs)
    tool = Path(__file__).resolve().parent
    plan = {"environment": record, "clips": clips, "seed": SEED, "pairs_per_clip": pairs,
            "schedule": tasks, "binaries": {side: digest(binaries / side) for side in SIDES},
            "tools": {name: digest(tool / name) for name in
                      ("Usage.h", "Runner.swift", "build.sh", "measure.py", "freeze.py")},
            "scope": "Buffered speech finalization through private AppKit readback",
            "pilot": args.pilot}
    with (folder / "plan.json").open("xb") as file:
        file.write(encode(plan))
    workers = {side: Worker(side, root, folder, binaries, plan) for side in SIDES}
    print("Prepared", {k: v["seconds"] for k, v in clips.items()}, "pairs", len(tasks), flush=True)
    with (folder / "rows.jsonl").open("xb") as output, contextlib.ExitStack() as stack:
        def log(phase, side, response, **fields):
            output.write(encode(dict(phase=phase, side=side, **fields, **response)))
            output.flush()

        for side in SIDES:
            worker = workers[side]
            stack.push(worker.close)
            ready = worker.start()
            require(ready["outcome"] == "ready" and ready["side"] == side and
                    ready["pcm"] == {name: clip["pcm_sha256"] for name, clip in clips.items()},
                    "Wrong worker or speech input")
            ready.pop("side")
            log("start", side, ready)
            log("load", side, worker.ask("prepare"))
            for name in TEXT:
                observed = worker.ask(name)
                log("cold" if name == "ordinary" else "prime", side, observed, clip=name)
                require(observed["outcome"] == "verified", side + " could not deliver a primer")
            print(side, "prepared and primed", flush=True)

        def idle(phase):
            for side, worker in workers.items():
                log(phase + "_begin", side, worker.ask("usage"), at_ns=time.monotonic_ns())
            time.sleep(1 if args.pilot else 15)
            for side, worker in workers.items():
                log(phase + "_end", side, worker.ask("usage"), at_ns=time.monotonic_ns())

        idle("before")
        for index, (name, first) in enumerate(tasks):
            for position, side in enumerate((first, SIDES[1 - SIDES.index(first)])):
                response = workers[side].ask(name)
                log("warm", side, response, index=index, position=position, clip=name)
            if (index + 1) % 50 == 0:
                print(index + 1, "pairs recorded", flush=True)
        idle("after")
    for side, worker in workers.items():
        require(speech_assets(worker.assets) == record["speech"]["assets"], "Model changed during replay")
        require(digest(binaries / side) == plan["binaries"][side], "Runner changed during replay")
    require(freeze(root, pin, Path.home() / CACHE) == record, "Final environment mismatch")
    with (folder / "completed.json").open("xb") as file:
        file.write(encode({item: digest(folder / item) for item in ("plan.json", "rows.jsonl")}))
    print("Sealed", len(tasks), "pairs", flush=True)


if __name__ == "__main__":
    main()
