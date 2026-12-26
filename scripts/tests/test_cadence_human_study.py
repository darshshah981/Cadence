"""Scorer arithmetic only. No fixture is a human observation."""

import csv
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/ReferenceComparison"))
import human


class PairedStudyTests(unittest.TestCase):
    def prepare(self, study="dictation"):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name) / "study"
        self.pin = human.prepare(self.folder, study, "1" * 40, "2" * 32)
        self.file = self.folder / "observations.csv"
        with self.file.open(newline="") as stream:
            data = list(csv.reader(stream))
        self.header, self.rows = data[0], data[1:]
        with self.assertRaises(SystemExit):
            human.score(self.folder, self.pin)
        with self.assertRaises(FileExistsError):
            human.prepare(self.folder, study, "1" * 40, "3" * 32)
        for row in self.rows:
            first = row[2] in ("manual", "baseline")
            row[3:] = ["usable", "2000" if first else "1000", "500", "100",
                       "5" if first else "1", "0", "0", "0", "4", "0"]

    def score(self):
        with self.file.open("w", newline="") as stream:
            csv.writer(stream).writerows([self.header, *self.rows])
        return human.score(self.folder, self.pin)

    def test_true_pairs_counterbalanced_order_exact_thresholds_and_privacy(self):
        self.prepare()
        plan = json.loads((self.folder / "plan.json").read_bytes())
        self.assertEqual(plan["baseline"], human.BASELINE)
        self.assertEqual(len(self.rows), 48)
        for first, second in zip(self.rows[:24], self.rows[24:]):
            self.assertEqual(first[1], second[1])
            self.assertNotEqual(first[2], second[2])
        for family in ("general", "coding", "messaging"):
            self.assertEqual(sum(row[1].startswith(family) and row[2] == "baseline" for row in self.rows[:24]), 4)
        report = self.score()
        self.assertIs(report["timeHalved"], True)
        self.assertIs(report["correctionsReduced80Percent"], True)
        self.assertEqual(report["arms"]["candidate"]["spentMs"]["recoveryMs"], 2400)
        self.assertNotIn("general-01", json.dumps(report))
        self.assertNotIn("spoken", json.dumps(plan))

    def test_failures_remain_ranked_and_never_earn_a_speed_or_correction_win(self):
        self.prepare()
        candidates = [r for r in self.rows if r[2] == "candidate"]
        candidates[0][3:7] = ["abandoned", "1", "0", "0"]
        candidates[0][7:10] = ["1", "1", "2"]
        report = self.score()
        self.assertEqual(report["pairsLosingUsableOutput"], 1)
        self.assertEqual(report["arms"]["candidate"]["manualCorrections"], 27)
        self.assertEqual(report["arms"]["candidate"]["outcomes"]["abandoned"], 1)
        self.assertIs(report["timeHalved"], False)
        self.assertIs(report["correctionsReduced80Percent"], False)
        for row in candidates:
            row[3] = "failed"
        report = self.score()
        self.assertIsNone(report["arms"]["candidate"]["medianToUsableMs"])
        self.assertIsNone(report["timeHalved"])
        self.assertIsNone(report["correctionsReduced80Percent"])

    def test_counterbalanced_arms_match_by_case_even_when_failure_counts_tie(self):
        self.prepare()
        case = self.rows[0][1]
        both = [row for row in self.rows if row[1] == case]
        for row in both:
            row[3] = "failed"
        self.assertEqual(self.score()["pairsLosingUsableOutput"], 0)
        # A different lost task matters even when the arm totals still tie.
        next(row for row in both if row[2] == "candidate")[3] = "usable"
        next(row for row in self.rows if row[1] != case and row[2] == "candidate")[3] = "failed"
        report = self.score()
        self.assertEqual(report["pairsLosingUsableOutput"], 1)
        self.assertIs(report["timeHalved"], False)
        self.assertIs(report["correctionsReduced80Percent"], False)

    def test_no_fictitious_gain_from_a_zero_baseline_or_an_incomplete_pair(self):
        self.prepare()
        for row in self.rows:
            row[7] = "0"
        self.assertIsNone(self.score()["correctionsReduced80Percent"])
        self.rows.pop()
        with self.assertRaises(SystemExit):
            self.score()

    def test_editing_stays_separate_and_invalid_observations_are_refused(self):
        self.prepare("editing")
        self.assertEqual(len(self.rows), 16)
        report = self.score()
        self.assertEqual(set(report["arms"]), {"manual", "versions"})
        self.assertEqual(report["arms"]["versions"]["medianTrust"], 4)
        self.assertNotIn("timeHalved", report)
        for idx, value in [(1, "made-up-case"), (3, "partial"), (4, "500"), (7, "2.5"),
                           (8, "-1"), (11, "6"), (12, "1"), (12, "free text")]:
            old = self.rows[0][idx]
            self.rows[0][idx] = value
            with self.subTest(idx=idx, value=value), self.assertRaises(SystemExit):
                self.score()
            self.rows[0][idx] = old
        path = self.folder / "plan.json"
        path.write_bytes(path.read_bytes() + b"\n")
        with self.assertRaises(SystemExit):
            self.score()


if __name__ == "__main__":
    unittest.main()
