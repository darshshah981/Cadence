"""Replay a pair of display runs against the same panel's known quiet appearance."""
import argparse
import json
from pathlib import Path

from display import check, score


def compare(reference, rows, *, backlog):
    # score() validates the complete 103-trial sequence, the real blocked
    # consumer and the pixel changes. A fast, consistently stale background
    # can still pass those per-run checks. Compare the *quiet* pixels too.
    result = score(rows)
    check(result["recognizerBacklog"] is backlog, "Wrong recognition condition")
    base = reference["settled"]
    for row in rows:
        check(all(row[key] == reference[key] for key in ("maxHz", "backingScale", "builtIn")),
              "Different display class")
        quiet = row["settled"]
        check(quiet["width"] == base["width"] and abs(quiet["ink"] - base["ink"]) <= 4 and
              all(abs(quiet[k] - base[k]) <= 2 for k in ("contrast", "left", "middle", "right")),
              f"Quiet bar changed on trial {row['index']}")
        check("firstDraw" in row, f"Missing live draw on trial {row['index']}")
    check(result["warm"]["periodMs"]["p95"] <= 1_050 / reference["maxHz"],
          "Display did not sustain its advertised cadence")
    return result


def read(path):
    return [json.loads(line) for line in path.read_bytes().splitlines()]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path, help="Known-good appearance on this display (.ndjson)")
    parser.add_argument("normal", type=Path)
    parser.add_argument("backlog", type=Path)
    args = parser.parse_args()
    reference = read(args.reference)
    score(reference)
    failed = False
    for backlog, path in [(False, args.normal), (True, args.backlog)]:
        result = compare(reference[0], read(path), backlog=backlog)
        starts = result["lateOrMissingAcknowledgements"]
        pulses = result["lateOrMissingWaveforms"]
        peak = result["warm"]["levelToDisplayPeriods"].get("maximum")
        print(f"{path.name}  {result['maxHz']} Hz  {result['warmPairs']} warm pairs  "
              f"{starts} late/missing starts  {pulses} late/missing pulses  peak {peak} periods")
        failed |= bool(starts or pulses)
    if failed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
