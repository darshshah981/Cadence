"""Read a completed controlled-host report. This helper never launches a host."""

import json
from pathlib import Path
import re
import sys
from uuid import UUID


EXPECTED_CASES = {
    "native-field-one-copy", "native-editor-multiline", "native-editor-unicode",
    "web-textarea-one-copy", "web-textarea-unicode", "web-contenteditable-one-copy",
    "cursor-button-unknown-insertion", "repeat-successful-insert-refused",
    "refuse-native-button", "refuse-web-button", "refuse-native-secure",
    "changed-field-refused", "other-process-refused", "different-bundle-refused",
    "recreated-window-refused", "cleared-capture-refused",
    "partial-event-reported-unconfirmed", "terminated-process-refused",
}


DELIVERIES = {
    "native-field-one-copy", "native-editor-multiline", "native-editor-unicode",
    "web-textarea-one-copy", "web-textarea-unicode", "web-contenteditable-one-copy",
    "cursor-button-unknown-insertion",
}
PEER_CASE = "different-bundle-refused"
DELIVERY_PHASES = ("ready", "prepare", "verify", "insert", "readback", "settled")
PEER_PHASES = ("ready", "launch-peer", "focus-peer", "probe-stale-host",
               "refuse", "refused", "peer-verified", "close-peer")
NEGATIVE_CONTROLS = {
    "staleForeground": "unexpectedForegroundApplication",
    "changedBeforePost": "foregroundChangedBeforePost",
    "oldGeneration": "replacedHostWindow",
}
REQUIRED_READS = {"pin", "pinned", "focus", "capability"}
ALLOWED_READS = REQUIRED_READS | {"frame", "cursorSetup", "cursor", "inspection"}
INSERT_TIMES = {"harness", "checkpoint", "writerExcludingCheckpoints"}


def observed_focus(events, *, peer=False, archived=False):
    """Require ordered samples and reject a transient excursion between them."""
    phases = PEER_PHASES if peer else DELIVERY_PHASES
    if archived:
        phases = tuple(p for p in phases if p != "probe-stale-host")
    if not isinstance(events, list):
        return False
    position = 0
    phase = None
    activations = []
    for sample in events:
        if not isinstance(sample, dict) or set(sample) != {"phase", "event", "role"}:
            return False
        role = sample["role"]
        if sample["event"] == "snapshot":
            if position >= len(phases) or sample["phase"] != phases[position]:
                return False
            phase = phases[position]
            position += 1
            expected = "peer" if peer and phase not in ("ready", "launch-peer") else "host"
            if phase == "focus-peer" and role == "host" and not activations:
                continue
            if role != expected:
                return False
        elif sample["event"] == "activation" and phase and sample["phase"] == phase:
            if not peer:
                if role != "host":
                    return False
            elif role == "peer" and phase in ("launch-peer", "focus-peer") and not activations:
                activations.append(role)
            elif role == "host" and phase == "close-peer" and activations == ["peer"]:
                activations.append(role)
            else:
                return False
        else:
            return False
    return position == len(phases) and (not peer or activations[:1] == ["peer"])


def trace_complete(report, *, archived=False):
    reads, times, focus = (report.get(key) for key in ("editorAccess", "editorNanoseconds", "foreground"))
    if not all(isinstance(d, dict) for d in (reads, times, focus)):
        return False
    if set(reads) != DELIVERIES or set(times) != DELIVERIES or set(focus) != DELIVERIES | {PEER_CASE}:
        return False
    for case in DELIVERIES:
        counts = reads[case]
        elapsed = times[case]
        if (not isinstance(counts, dict) or not isinstance(elapsed, dict)
                or not REQUIRED_READS <= set(counts) <= ALLOWED_READS
                or set(elapsed) != set(counts) | INSERT_TIMES
                or not all(type(n) is int and 0 < n <= 2**64 - 1
                           for n in (*counts.values(), *elapsed.values()))
                or not observed_focus(focus[case])):
            return False
    return (observed_focus(focus[PEER_CASE], peer=True, archived=archived)
            and (archived or report.get("negativeControls") == NEGATIVE_CONTROLS))


def complete(report, *, archived=False):
    if not isinstance(report, dict):
        return False
    version = report.get("schemaVersion")
    if type(version) is not int or (version != 3 and not (archived and version == 2)):
        return False
    # V2 predates the focus observer. Archived results are never accepted
    # by the live CLI or by the v3 safety study.
    if version == 3 and not trace_complete(report):
        return False
    if version == 2 and ("foreground" in report or "editorNanoseconds" in report):
        if not trace_complete(report, archived=True):
            return False
    if (report.get("crossBundleTarget") != "synthetic-peer"
            or report.get("syntheticOnly") is not True or report.get("status") != "passed"
            or report.get("accessibilityTrustedInActualTestProcess") is not True):
        return False
    for key in ("expectedCaseCount", "completedCaseCount", "passedCaseCount", "failedCaseCount"):
        expected = 0 if key == "failedCaseCount" else len(EXPECTED_CASES)
        if type(report.get(key)) is not int or report[key] != expected:
            return False
    rows = report.get("cases")
    if not isinstance(rows, list) or len(rows) != len(EXPECTED_CASES):
        return False
    if not all(isinstance(row, dict) and isinstance(row.get("id"), str)
               and row.get("status") == "passed" for row in rows):
        return False
    if {row["id"] for row in rows} != EXPECTED_CASES:
        return False
    for key in ("hostBinarySHA256", "alternateHostBinarySHA256"):
        if not isinstance(report.get(key), str) or not re.fullmatch(r"[0-9a-f]{64}", report[key]):
            return False
    for key in ("hostProcessID", "alternateHostProcessID", "otherHostProcessID"):
        if type(report.get(key)) is not int or report[key] <= 0:
            return False
    if report["hostProcessID"] in (report["alternateHostProcessID"], report["otherHostProcessID"]):
        return False
    try:
        return UUID(report["hostInstanceID"]) != UUID(report["alternateHostInstanceID"])
    except (KeyError, TypeError, ValueError, AttributeError):
        return False


def main(path, runner_status):
    try:
        with path.open("rb") as source:
            report = source.read(1_048_577)
        if len(report) > 1_048_576:
            raise ValueError("oversized report")
        report = json.loads(report)
        if not isinstance(report, dict):
            raise ValueError("missing report object")
    except (OSError, ValueError):
        print(json.dumps({"integrationPassed": False, "status": "missing_evidence"}))
        return 1
    passed = runner_status == 0 and complete(report)
    status = report.get("status")
    if status not in ("blocked_permission", "blocked_desktop", "blocked_configuration",
                      "passed", "failed", "failed_setup", "running", "preflight"):
        status = "unknown"
    count = report.get("passedCaseCount")
    print(json.dumps({"integrationPassed": passed, "status": status,
                      "passedCases": count if type(count) is int else 0,
                      "report": str(path)}, sort_keys=True))
    if passed:
        return 0
    return {"blocked_permission": 3, "blocked_desktop": 4}.get(status, 1)


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]), int(sys.argv[2])))
