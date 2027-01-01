"""Prepare only the pinned public speech fixtures for PublicTerms.swift.

AI-Terms by Ronan McGovern, Trelis Research. Earnings25 by Denglin Jiang
et al., Bloomberg. See README.md for data sources, licenses and changes.
"""

from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

import pyarrow.parquet as pq


AI_TERMS = "fa0cc5c03e4772afb7a92478fbf36d270ca199c66753030a48f2a36afad9bd1a"
CALLS = {
    6: "5bbd6d73d32467407899cf435f6dde6a8ce075a0bc89c2cc793696445f015faf",
    19: "bd30518fde049e57a0071a96ffff174ad162d91bb64ab598c2c6ce711147cd84",
}
# Freeze the target inventory independently of changes to the app's vocabulary.
# Prefer the complete product name to a shorter company name inside it.
NAMES = """AMD|ASML|AWS|Adobe|AirPods|AirPods Pro|Alexa|Amazon|Amazon Bedrock|Android|Anthropic|Apple|
Apple Intelligence|Apple News|Apple Pay|Apple Podcasts|Apple TV|Apple Watch|Apple silicon|Asana|Azure|
Baidu|Broadcom|ChatGPT|Claude|Cohere|Coinbase|Copilot|CrowdStrike|Cursor|DoorDash|EC2|Figma|Figure AI|
GPT|GPT-4.1|GPT-5|Gemini|GitHub|GitHub Copilot|Google|Google Gemini|Google Search|Grok|IBM|Instacart|
Intel|Klarna|LinkedIn|Mac Studio|Mac mini|MacBook|MacBook Air|MacBook Pro|Meta|Microsoft|
Microsoft 365 Copilot|Microsoft Copilot|NVIDIA|Netflix|OpenAI|OpenTable|PayPal|PowerPoint|Prime Video|
Qualcomm|Ray-Ban Meta|SAP|SQL|Salesforce|Samsung|ServiceNow|Snapdragon|Snowflake|SoundCloud|Splunk|
Spotify|Teams|Uber|Uber Eats|Venmo|Vision Pro|Waymo|Windows|Wiz|Workday|Xbox|Zoox|eBay|iMac|iOS|iPad|
iPadOS|iPhone|xAI""".replace("\n", "").split("|")
LONGEST = sorted(NAMES, key=lambda term: (-len(term), term))
PATTERN = re.compile(r"(?<!\w)(?:" + "|".join(map(re.escape, LONGEST)) + r")(?!\w)")


def read_rows(path, expected, columns):
    with path.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != expected:
            raise SystemExit("Unrecognized input. Use the original public files listed in README.md.")
        stream.seek(0)
        for batch in pq.ParquetFile(stream).iter_batches(batch_size=1, columns=columns):
            yield batch.to_pylist()[0]


def decode(audio):
    return subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", "error", "-protocol_whitelist", "pipe",
         "-i", "pipe:0", "-ar", "16000", "-ac", "1", "-f", "s16le", "pipe:1"],
        input=audio["bytes"], stdout=subprocess.PIPE, timeout=90, check=True
    ).stdout


def excerpts(segments):
    group = []
    for segment in segments:
        if group and (
            segment["speaker_id"] != group[0]["speaker_id"]
            or segment["end"] - group[0]["start"] > 11.5
            or segment["start"] - group[-1]["end"] > 1.1
        ):
            yield group
            group = []
        group.append(segment)
    if group:
        yield group


def company_audio(path, index):
    fields = ["segments", "duration_s", "audio"]
    for row in read_rows(path, CALLS[index], fields):
        audio = None
        for group in excerpts(row["segments"]):
            start, end = group[0]["start"], group[-1]["end"]
            if not 1.55 <= end - start <= 22:
                continue
            mentions = PATTERN.findall(" ".join(s["text"] for s in group))
            if not mentions:
                continue
            if audio is None:
                audio = decode(row["audio"])
                if abs(len(audio) / 32000 - row["duration_s"]) >= 0.4:
                    raise SystemExit("Audio and reference durations differ.")
            first = round(max(0, start - 0.175) * 16000)
            last = round(min(end + 0.175, row["duration_s"]) * 16000)
            labels = [{"text": term, "category": f"earnings-{index}"} for term in mentions]
            yield audio[2 * first:2 * last], labels


def main():
    if len(sys.argv) not in (3, 5):
        raise SystemExit("Use public-terms.sh with one or three public files.")
    directory, benchmark, *calls = map(Path, sys.argv[1:])
    labels = []

    def store(pcm, terms):
        if not terms or not 0 < len(pcm) <= 960000 or len(pcm) % 2:
            raise SystemExit("Incomplete public recording.")
        with (directory / f"{len(labels)}.pcm").open("xb") as stream:
            stream.write(pcm)
        labels.append(terms)

    for row in read_rows(benchmark, AI_TERMS, ["audio", "entities"]):
        store(decode(row["audio"]), json.loads(row["entities"]))
    if len(labels) != 12 or sum(map(len, labels)) != 64:
        raise SystemExit("Unexpected AI-Terms split.")
    for shard, path in zip(CALLS, calls):
        for audio, terms in company_audio(path, shard):
            store(audio, terms)
    if calls:
        counts = Counter(t["category"] for clip in labels[12:] for t in clip)
        if len(labels) != 681 or counts != {"earnings-6": 508, "earnings-19": 312}:
            raise SystemExit("Unexpected Earnings25 excerpt set.")
    with (directory / "labels.json").open("x", encoding="utf-8") as f:
        json.dump(labels, f)


if __name__ == "__main__":
    main()
