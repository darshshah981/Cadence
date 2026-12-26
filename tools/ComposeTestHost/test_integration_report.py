"""Offline controls for the signed insertion evidence reader."""
import copy
import unittest

import verify_integration_report as reader


def sample(phase, role="host", event="snapshot"):
    return {"phase": phase, "role": role, "event": event}


def fixture():
    reads = {case: dict.fromkeys(reader.REQUIRED_READS, 1) for case in reader.DELIVERIES}
    elapsed = {case: dict.fromkeys(reader.REQUIRED_READS | reader.INSERT_TIMES, 100) for case in reads}
    traces = {case: [sample(p) for p in reader.DELIVERY_PHASES] for case in reads}
    traces[reader.PEER_CASE] = [
        sample("ready"), sample("launch-peer"), sample("launch-peer", "peer", "activation"),
        *(sample(p, "peer") for p in reader.PEER_PHASES[2:]),
        sample("close-peer", "host", "activation"),
    ]
    return {
        "schemaVersion": 3, "status": "passed", "syntheticOnly": True,
        "accessibilityTrustedInActualTestProcess": True, "crossBundleTarget": "synthetic-peer",
        "expectedCaseCount": 18, "completedCaseCount": 18, "passedCaseCount": 18, "failedCaseCount": 0,
        "hostBinarySHA256": "a" * 64, "alternateHostBinarySHA256": "b" * 64,
        "hostInstanceID": "0909e678-c63e-410b-b1fd-361747779249",
        "alternateHostInstanceID": "ecfbb32c-3368-4de4-9bef-c711da506e71",
        "hostProcessID": 10, "otherHostProcessID": 11, "alternateHostProcessID": 12,
        "cases": [{"id": case, "status": "passed"} for case in sorted(reader.EXPECTED_CASES)],
        "editorAccess": reads, "editorNanoseconds": elapsed, "foreground": traces,
        "negativeControls": reader.NEGATIVE_CONTROLS.copy(),
    }


class IntegrationReportTests(unittest.TestCase):
    def test_complete_report_with_immediate_or_deferred_activation(self):
        report = fixture()
        self.assertTrue(reader.complete(report))
        trace = report["foreground"][reader.PEER_CASE]
        trace[2:4] = [sample("focus-peer"), sample("focus-peer", "peer", "activation")]
        self.assertTrue(reader.complete(report))

    def test_no_downgrade_to_unobserved_success(self):
        report = fixture()
        for key in ("editorNanoseconds", "foreground", "negativeControls"):
            del report[key]
            self.assertFalse(reader.complete(report))
        report["schemaVersion"] = 2
        self.assertFalse(reader.complete(report))
        self.assertTrue(reader.complete(report, archived=True))

    def test_invalid_counts_and_measurements(self):
        case = "web-textarea-unicode"
        for key in ("editorAccess", "editorNanoseconds"):
            for invalid in (None, False, True, -1, 0, 2**64, 1.5, float("nan")):
                with self.subTest(key=key, invalid=invalid):
                    report = fixture()
                    report[key][case]["pin"] = invalid
                    self.assertFalse(reader.complete(report))
        for key in ("editorAccess", "editorNanoseconds", "foreground", "negativeControls"):
            report = fixture()
            report[key].pop(next(iter(report[key])))
            self.assertFalse(reader.complete(report))

    def test_foreign_activation_or_incomplete_order_invalidates_success(self):
        report = fixture()
        case = "native-editor-unicode"
        for changed in (sample("insert", "other", "activation"), sample("verify", "unknown", "activation"),
                        sample("insert", "peer"), sample("readback"), sample("insert", "host", "invalid"), {}):
            copy_report = copy.deepcopy(report)
            copy_report["foreground"][case].insert(4, changed)
            self.assertFalse(reader.complete(copy_report))
        report["foreground"][case][3]["role"] = "other"
        self.assertFalse(reader.complete(report))

    def test_peer_requires_real_observed_transfer_and_no_return_during_refusal(self):
        for i in (0, 2, 3, 4, 5, 6, 7):
            with self.subTest(index=i):
                report = fixture()
                report["foreground"][reader.PEER_CASE].pop(i)
                self.assertFalse(reader.complete(report))
        report = fixture()
        events = report["foreground"][reader.PEER_CASE]
        events.insert(3, events[2].copy())
        self.assertFalse(reader.complete(report))
        events.pop(3)
        events.insert(6, sample("refuse", "host", "activation"))
        self.assertFalse(reader.complete(report))

    def test_missing_control_duplicate_case_or_reused_host_is_not_proof(self):
        for key in ("changedBeforePost", "oldGeneration", "staleForeground"):
            report = fixture()
            report["negativeControls"][key] = "passed"
            self.assertFalse(reader.complete(report))
        report = fixture()
        report["cases"][0] = report["cases"][1]
        self.assertFalse(reader.complete(report))
        report = fixture()
        report["alternateHostInstanceID"] = report["hostInstanceID"]
        self.assertFalse(reader.complete(report))
