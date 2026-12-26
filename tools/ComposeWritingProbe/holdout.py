"""Freeze fresh synthetic recordings. Verify with a separately retained receipt without revealing answers."""
import argparse
from array import array
from collections import Counter
import hashlib
import json
import math
import os
from pathlib import Path
import random
import secrets
import subprocess
import sys
import tempfile
import wave

KINDS = ("names", "code", "long-pause", "accent", "language-switch", "noise",
         "revision", "email", "meeting")
VOICES = ("Samantha", "Daniel", "Moira", "Karen", "Tessa", "Rishi")
RNG = secrets.SystemRandom()
RATE = 16_000


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def digest(buf):
    return hashlib.sha256(buf).hexdigest()


def save(path, data):
    with path.open("x") as f:
        json.dump(data, f, sort_keys=True, indent=2, ensure_ascii=False)
        f.write("\n")


def example(kind, index):
    a, b = RNG.sample(["Ari", "Anika", "Rohan", "Meera", "Fiona", "Maëlle", "Joaquín",
                       "Vikram", "Noor", "Tenzin", "Uma", "Elias", "Zoya", "Isla"], 2)
    day, other = RNG.sample(["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"], 2)
    thing = RNG.choice(["rental estimate", "floor plan", "festival schedule", "station map",
                        "safety briefing", "flight inventory", "supplier agreement", "survey design"])
    hour, price = RNG.randint(2, 9), RNG.randint(14, 92)
    voice = RNG.choice(VOICES)
    zone = RNG.choice(["London", "New York", "Delhi", "Singapore"])
    if kind == "names":
        words = f"Ask {a} to leave the {thing} with {b} by {day}. Keep {a} as the contact."
        expected = f"Contact and actor {a}. Recipient {b}. {thing} due by {day}."
    elif kind == "code":
        stem = RNG.choice(["invoice", "inventory", "preview", "dispatch", "checkout", "routing"])
        flag = RNG.choice(["dry-run", "no-cache", "strict", "verbose"])
        words = f"Review {stem} dot swift using dash dash {flag}. Do not edit it. Explain line {price} to {a}."
        expected = f"Inspect {stem}.swift with --{flag}. Explain line {price} to {a}. No changes."
    elif kind == "long-pause":
        return [(voice, f"The {thing} is due on {day}.", RNG.randint(28, 57) * 100),
                (voice, f"Correction, {other} if {a} approves.", 0)], \
            f"{thing} due {other} only with {a}'s approval. {day} is superseded."
    elif kind == "accent":
        voice = ("Rishi", "Moira", "Tessa", "Karen")[index]
        words = f"{b} can review the {thing} at {hour} in the afternoon {zone} time on {day}, provisionally."
        expected = f"Tentative review by {b} on {day} at {hour} p.m. {zone} time."
    elif kind == "language-switch":
        language, phrase, meaning = [
            ("Mónica", "Todavía no está aprobado.", "not yet approved"),
            ("Thomas", "Ne confirmez pas encore.", "do not confirm yet"),
            ("Lekha", "अभी इसकी मंज़ूरी नहीं मिली है।", "not yet approved"),
            ("Paulina", "No hay que enviarlo hoy.", "do not send today")][index]
        return [(voice, f"{a} will review the {thing} on {day}.", 200), (language, phrase, 250),
                (voice, f"Please keep {b} informed.", 0)], \
            f"{a} reviews {thing} on {day}. Preserve the switch and meaning '{meaning}'. Notify {b}."
    elif kind == "noise":
        words = f"{a} approved {price} dollars per month for the {thing}, not per person."
        expected = f"{a} approved {price} dollars per month, never per person, for the {thing}."
    elif kind == "revision":
        words = f"Tell {a} that {b} approved the {thing}. Actually, {b} requested it and approval is pending."
        expected = f"Address {a}. {b} requested the {thing}. Approval is still pending."
    elif kind == "email":
        words = (f"Draft a brief email to {a} about the {thing}. Include a subject and two points. "
                 f"{b} approved {price} dollars for printing. The {day} delivery is not confirmed.")
        expected = f"Email to {a} with subject and two points. {b} approved {price} dollars printing only. {day} unconfirmed."
    else:
        return [(voice, f"Meeting follow-up. {a} will send the {thing} by {day}.", 550),
                (RNG.choice([v for v in VOICES if v != voice]),
                 f"{b} may review it on {other}. We did not approve the {price} dollar fee.", 0)], \
            f"{a} sends {thing} by {day}. {b} may review on {other}. {price} dollars not approved."
    return [(voice, words, 0)], expected


def render(parts, noise):
    samples = array("h")
    require(sys.byteorder == "little" and samples.itemsize == 2, "Expected little-endian PCM16")
    with tempfile.TemporaryDirectory() as directory:
        for i, (voice, words, pause_ms) in enumerate(parts):
            take = Path(directory) / f"{i}.wav"
            subprocess.run(["/usr/bin/say", "-v", voice, "-r", str(RNG.randint(140, 185)), "-o", take,
                            "--data-format=LEI16@16000", words], check=True, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
            with wave.open(str(take), "rb") as f:
                require(f.getparams()[:3] == (1, 2, RATE), "Incompatible speech asset")
                clip = array("h", f.readframes(f.getnframes()))
            require(len(clip) >= 3_200 and max(map(abs, clip)) > 200, "Empty speech")
            samples.extend(clip)
            samples.extend(array("h", [0]) * (16 * pause_ms))
    if noise is not None:
        rng = random.Random(secrets.randbits(128))
        rms = math.sqrt(sum(x * x for x in samples) / len(samples))
        level = rms / (10 ** (noise / 20))
        mixed = [x + rng.gauss(0, level) for x in samples]
        scale = min(1.0, 32766 / max(map(abs, mixed)))
        samples = array("h", (round(x * scale) for x in mixed))
    return samples


def freeze(directory):
    os.umask(0o077)
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    records = []
    for kind in KINDS:
        for index in range(4):
            parts, expected = example(kind, index)
            snr = (8, 12, 16, 20)[index] if kind == "noise" else None
            samples = render(parts, snr)
            name = secrets.token_hex(16) + ".wav"
            with (directory / name).open("xb") as output:
                with wave.open(output, "wb") as audio:
                    audio.setparams((1, 2, RATE, len(samples), "NONE", "not compressed"))
                    audio.writeframes(samples.tobytes())
            records.append({"kind": kind, "file": name, "parts": parts, "expected": expected,
                            "sha256": digest((directory / name).read_bytes()), "frames": len(samples),
                            "targetSNRdB": snr})
    RNG.shuffle(records)
    save(directory / "references.json", records)
    receipt = inspect(directory)
    save(directory / "receipt.json", receipt)
    return receipt


def inspect(directory):
    require(not directory.is_symlink() and directory.stat().st_mode & 0o077 == 0, "Private directory required")
    source = directory / "references.json"
    require(not source.is_symlink(), "Invalid reference file")
    raw = source.read_bytes()
    rows = json.loads(raw)
    require(Counter(r["kind"] for r in rows) == Counter({k: 4 for k in KINDS}), "Incomplete cohort")
    require(len({r["sha256"] for r in rows}) == len(rows), "Unexpected duplicate audio")
    spoken = {" ".join(p[1] for p in row["parts"]) for row in rows}
    known = json.loads(Path(__file__).with_name("cases.json").read_bytes())
    require(len(spoken) == len(rows) and not spoken.intersection(r["speech"] for r in known),
            "Repeated text or exposed writing example")
    allowed = {"references.json", "receipt.json"} | {r["file"] for r in rows}
    require(all(p.name in allowed for p in directory.iterdir()), "Unexpected holdout file")
    for r in rows:
        path = directory / r["file"]
        require(path.parent == directory and path.suffix == ".wav" and not path.is_symlink()
                and digest(path.read_bytes()) == r["sha256"], "Audio digest changed")
        with wave.open(str(path), "rb") as audio:
            require(audio.getparams()[:4] == (1, 2, RATE, r["frames"])
                    and len(audio.readframes(r["frames"])) == 2 * r["frames"], "Invalid audio")
    return {"schema": 1, "syntheticOnly": True, "independentCustody": False,
            "sourceSHA256": digest(Path(__file__).read_bytes()), "referenceSHA256": digest(raw),
            "counts": dict(Counter(r["kind"] for r in rows)), "examples": len(rows),
            "audioFrames": sum(r["frames"] for r in rows), "sampleRate": RATE,
            "audioSHA256": sorted(r["sha256"] for r in rows)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["freeze", "verify"])
    parser.add_argument("directory", type=Path)
    parser.add_argument("--receipt", type=Path, help="Trusted receipt from the freeze, required for verify")
    args = parser.parse_args()
    if args.action == "freeze":
        result = freeze(args.directory)
    else:
        require(args.receipt is not None, "Specify --receipt")
        result = inspect(args.directory)
        require(result == json.loads(args.receipt.read_bytes()), "Frozen cohort changed")
    print(args.action, result["examples"], "clips,", result["audioFrames"], "frames,", result["referenceSHA256"])
