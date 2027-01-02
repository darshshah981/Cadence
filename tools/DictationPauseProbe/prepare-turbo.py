"""Prepare a frozen, speaker-disjoint subset of public LibriSpeech for Turbo.swift."""

from hashlib import file_digest, sha256
from pathlib import Path
import json
import re
import subprocess
import sys
import tarfile


# LibriSpeech test-clean and test-other, OpenSLR 12. See README.md for attribution.
SOURCES = (
    "39fde525e59672dc6d1551919b1478f724438a95aa55f874b576be21967e6c23",
    "d09c181bba5cf717b3dee7d4d592af11a3ee3a09e08ae025c5506f6ebe961c29",
)


def rank(key):
    return sha256(key.encode("ascii")).digest()


def select(source, digest, cohort):
    audio = {}
    by_speaker = {}
    with source.open("rb") as stream:
        if file_digest(stream, "sha256").hexdigest() != digest:
            raise SystemExit("Use the original test-clean and test-other archives in that order.")
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r|gz") as archive:
            for entry in archive:
                if not entry.isfile():
                    continue
                name = Path(entry.name).name
                if name.endswith(".trans.txt"):
                    for row in archive.extractfile(entry).read().decode().splitlines():
                        key, reference = row.split(" ", 1)
                        if re.fullmatch(r"\d+-\d+-\d+", key):
                            by_speaker.setdefault(key.split("-")[0], {})[key] = reference
                elif name.endswith(".flac") and entry.size < 380_000:
                    audio[name[:-5]] = archive.extractfile(entry).read()

    speakers = sorted(by_speaker, key=rank)
    bands = [(1, 6), (7, 14), (15, 26), (27, 45)]
    # For a full streaming run, pick a different utterance per speaker,
    # alternating the band order so both shortcuts see every length.
    fresh = cohort == "fresh"
    count = 0
    for speaker in speakers[:12] if cohort == "development" else speakers[12:]:
        labels = by_speaker[speaker]
        ordered = sorted(labels, key=rank)
        if fresh and count == 12:
            break
        band = (count + count // 4 + SOURCES.index(digest)) % 4
        for lo, hi in [bands[band]] if fresh else bands:
            eligible = [key for key in ordered if key in audio and lo <= len(labels[key].split()) <= hi]
            if len(eligible) < (2 if fresh else 1):
                continue
            key = eligible[1 if fresh else 0]
            pcm = subprocess.run(
                ["ffmpeg", "-nostdin", "-loglevel", "error", "-protocol_whitelist", "pipe",
                 "-i", "pipe:0", "-ac", "1", "-ar", "16000", "-f", "f32le", "pipe:1"],
                input=audio[key], stdout=subprocess.PIPE, timeout=60, check=True
            ).stdout
            if 1_600 * 4 <= len(pcm) <= 450_000 * 4 and len(pcm) % 4 == 0:
                count += 1
                yield pcm, labels[key]


def main():
    sizes = {"development": 93, "holdout": 190, "fresh": 24}
    if len(sys.argv) != 5 or sys.argv[2] not in sizes:
        raise SystemExit("Use turbo.sh with the two public test archives.")
    target = Path(sys.argv[1])
    cohort = sys.argv[2]
    labels = []
    for index, (source, digest) in enumerate(zip(sys.argv[3:], SOURCES)):
        for pcm, reference in select(Path(source), digest, cohort):
            with (target / f"{len(labels)}.pcm").open("xb") as out:
                out.write(pcm)
            labels.append({"source": ("clean", "other")[index], "reference": reference})
    if len(labels) != sizes[cohort]:
        raise SystemExit("Unexpected sample count.")
    with (target / "labels.json").open("x", encoding="utf-8") as out:
        json.dump(labels, out)


if __name__ == "__main__":
    main()
