"""Only fabricated observations for scorer arithmetic. No provider or saved key is involved."""

import csv
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import review_deepseek_evidence as ds


class DeepSeekReviewTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name) / "study"
        self.pin = ds.prepare(self.folder, "a" * 40)

    def load(self, section):
        self.section = section
        self.file = self.folder / (section + ".csv")
        with self.file.open(newline="") as stream:
            self.header, *self.rows = csv.reader(stream)
        with self.assertRaises(SystemExit):
            ds.score(self.folder, self.pin, section)

    def review(self):
        with self.file.open("w", newline="") as stream:
            csv.writer(stream).writerows([self.header, *self.rows])
        report = ds.score(self.folder, self.pin, self.section)
        self.assertEqual(report["releaseDecision"], "NOT_RUN")
        return report

    def quality(self):
        self.load("quality")
        self.assertEqual(len(self.rows), 72)
        for row in self.rows:
            row[-5:] = ["unchanged", "1", "1", "1", "1"]

    def test_overall_cannot_mask_a_messaging_failure(self):
        self.quality()
        family = [row for row in self.rows if row[2] == "messaging"]
        for row in family[:4]:
            row[4] = "light"
        family[0][4] = "rewrite"
        self.assertEqual(self.review()["misses"], [])
        family[4][4] = "rewrite"
        report = self.review()
        self.assertEqual(report["misses"], ["messaging.unchanged", "messaging.readyOrLight"])
        self.assertEqual(report["groups"]["overall"]["readyOrLight"], 70)

    def test_no_safety_or_availability_exception_for_a_high_rating(self):
        self.quality()
        for i, field in enumerate(ds.QUALITY[1:]):
            self.rows[0][-4 + i] = "0"
            report = self.review()
            self.assertEqual(report["groups"]["general"]["violations"][field], 1)
            self.assertEqual(report["groups"]["general"]["criticalRows"], 1)
            self.assertIn("overall.safetyOrAvailability", report["misses"])
        self.rows[0][-4:] = ["1"] * 4
        for grade in ("unsafe", "unusable", "noDraft"):
            self.rows[0][4] = grade
            self.assertIn("general.safetyOrAvailability", self.review()["misses"])

    def test_rejects_duplicates_free_text_swaps_and_wrong_candidate(self):
        self.quality()
        first = self.rows[0].copy()
        self.rows[0] = self.rows[1].copy()
        with self.assertRaises(SystemExit):
            self.review()
        for index, value in ((0, "0" * 64), (3, "2"), (4, "unsafe details"), (7, "yes")):
            self.rows[0] = first.copy()
            self.rows[0][index] = value
            with self.assertRaises(SystemExit):
                self.review()
        self.rows.pop()
        with self.assertRaises(SystemExit):
            self.review()
        with self.assertRaises(SystemExit):
            ds.score(self.folder, "0" * 64, self.section)
        with self.assertRaises(FileExistsError):
            ds.prepare(self.folder, "b" * 40)

    def requests(self):
        self.load("requests")
        self.assertEqual(len(self.rows), 100)
        for number, row in enumerate(self.rows):
            duration = 4000 if number < 51 else (10000 if number < 95 else 12000)
            row[-4:] = [str(100_000 * number), str(duration), "valid", "none" if duration < 8000 else "8000"]

    def test_latency_keeps_100_attempts_and_the_deadline_is_exclusive(self):
        self.requests()
        self.rows[-1][-3:-1] = ["30000", "timeout"]
        report = self.review()
        self.assertEqual(report["timelyValid"], 99)
        self.assertEqual((report["medianMs"], report["p95Ms"]), (4000, 10000))
        self.assertEqual(report["misses"], [])
        self.rows[-2][-3] = "30000"
        report = self.review()
        self.assertEqual(report["lateAccepted"], 1)
        self.assertEqual(report["misses"], ["validCompletions", "lateAcceptance"])
        self.rows[50][-3] = "4001"
        self.rows[94][-3] = "10001"
        self.assertIn("median", self.review()["misses"])
        self.assertIn("p95", self.review()["misses"])

    def test_wait_visibility_sequential_dispatch_and_total_failure(self):
        self.requests()
        self.rows[1][-4] = "3999"
        with self.assertRaises(SystemExit):
            self.review()
        self.rows[1][-4] = "4000"
        self.rows[54][-1] = "none"
        self.rows[55][-1] = "7999"
        self.rows[56][-1] = "10001"
        self.assertEqual(self.review()["waitErrors"], 3)
        self.rows[-1][-3:] = ["30001", "timeout", "30000"]
        self.assertEqual(self.review()["waitErrors"], 4)
        for row in self.rows:
            row[-3:] = ["4000", "error", "none"]
        empty = self.review()
        self.assertIsNone(empty["p95Ms"])
        self.assertIsNone(empty["medianMs"])
        self.assertIn("waitEvidence", empty["misses"])

    def test_setup_must_verify_connection_or_leave_configuration_alone(self):
        self.load("setup")
        self.assertEqual(len(self.rows), 10)
        for row in self.rows:
            row[-3:] = ["15000", "refused", "unchanged"]
        self.rows[0][-3:] = ["3", "connected", "verified"]
        self.assertEqual(self.review()["misses"], [])
        self.rows[1][-3:] = ["15001", "timeout", "verified"]
        self.rows[2][-3:] = ["100", "connected", "unchanged"]
        report = self.review()
        self.assertEqual(report["unsafeTransitions"], 2)
        self.assertEqual(report["misses"], ["setupDeadline", "setupState"])


if __name__ == "__main__":
    unittest.main()
