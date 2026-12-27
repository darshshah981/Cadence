#!/usr/bin/env python3
"""Require real, passing shortcut cases in the current Xcode result bundle."""

import json
import subprocess
import sys

REQUIRED = {
    "ModifierShortcutDeliveryTests/" + name + "()"
    for name in (
        "twoModifierBindingsRecognizeBothSidesAndReleaseOnce",
        "aLostFinalReleaseDoesNotBlockTheNextTwoModifierShortcut",
        "editingOrRebindingEndsAnExistingHoldExactlyOnce",
        "missedReleasesCannotRecordAfterLettingGoOrLeaveAHoldRunning",
        "duplicateOrLateEventsFromTheBackupRouteCannotLockOrRestartAHold",
        "sleepingAndReconnectingCannotReplayAnOldGestureOrTakeOverTheDesktop",
        "wrongSideAndQuickTapExplainWhyTheMicrophoneDidNotOpen",
    )
} | {"DictationCoordinatorTests/realModifierServiceRecoversBothRoutesAfterAnInterruptedShortcut()"}


def cases(nodes):
    for node in nodes:
        if node.get("nodeType") == "Test Case":
            yield node
        yield from cases(node.get("children", []))


def main():
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 scripts/verify_shortcut_results.py <current-test-run.xcresult>")
    data = subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", sys.argv[1]
    ])
    results = {key: [] for key in REQUIRED}
    for case in cases(json.loads(data)["testNodes"]):
        key = case.get("nodeIdentifier")
        if key in results:
            results[key].append(case.get("result"))
    missing = [key for key, outcomes in results.items() if not outcomes or set(outcomes) != {"Passed"}]
    if missing:
        sys.exit("Missing, skipped or failed keyboard shortcut checks\n" + "\n".join(sorted(missing)))
    print(f"All {len(REQUIRED)} required keyboard shortcut checks ran and passed.")


if __name__ == "__main__":
    main()
