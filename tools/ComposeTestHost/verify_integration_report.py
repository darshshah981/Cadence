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


def complete(report):
    if (type(report.get("schemaVersion")) is not int or report["schemaVersion"] != 2
            or report.get("crossBundleTarget") != "synthetic-peer"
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
