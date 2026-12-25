#!/usr/bin/env python3
"""Measure production HUD clock behavior; never opens a mic or loads a model."""
import json
import math
import os
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
output = root / "Build" / "ShortcutResponsiveness"
output.mkdir(parents=True, exist_ok=True)
log = output / "measurement.log"
with log.open("w") as stream:
    result = subprocess.run([
        "xcodebuild", "test", "-project", "Cadence.xcodeproj", "-scheme", "Cadence",
        "-configuration", "Debug", "-destination", "platform=macOS",
        "-derivedDataPath", os.environ.get("CADENCE_INTEGRATION_DERIVED_DATA", ".derived-data-contracts"),
        "-only-testing:CadenceTests/ShortcutFeedbackLatencyTests",
        "CODE_SIGNING_ALLOWED=NO",
    ], cwd=root, stdout=stream, stderr=subprocess.STDOUT)
if result.returncode:
    raise SystemExit("Measurement failed; inspect " + str(log))
marker = "SHORTCUT_FEEDBACK_METRICS "
samples = [json.loads(line.split(marker, 1)[1])
           for line in log.read_text().splitlines() if marker in line]
if len(samples) != 1:
    raise SystemExit("Expected exactly one measurement result")
sample = samples[0]
keys = {f"{mode}_{fps}_audio_response_ms" for mode in ("dictation", "scribe") for fps in (60, 120)}
if not isinstance(sample, dict) or set(sample) != keys | {"completed", "audio_response_ms"}:
    raise SystemExit("The four display-clock observations are required")
if any(type(value) not in (int, float) or not math.isfinite(value) or value <= 0 for value in sample.values()):
    raise SystemExit("Invalid display-clock observation")
if sample["completed"] != 1 or sample["audio_response_ms"] != max(sample[key] for key in keys):
    raise SystemExit("Inconsistent display-clock summary")
print(json.dumps(sample, sort_keys=True))
