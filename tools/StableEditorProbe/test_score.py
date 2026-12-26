"""Synthetic validation of the scorer. These rows never count as live evidence."""
import unittest

import score


def make_logs():
    logs = {}
    for app, blocks in score.BLOCKS.items():
        lines = []
        for role, start, end in blocks:
            for trial in range(start, end + 1):
                lines.append(f"trial={trial} role={role} outcome=exact stage=delivery attempts=1 "
                             "accepted=true readback_ns=1000 reason=none")
            total = end - start + 1
            lines.append(f"block={role} count={total} exact={total} settled=true")
        native = app == "textedit"
        cleanup = "documents" if native else "profile"
        lines.extend([f"checked_fields={2 if native else 5} sibling_unchanged=true",
                      f"closed_own_process=true disposable_{cleanup}_removed=true", "study=complete"])
        logs[app] = "\n".join(lines)
    return logs


class ScoringTests(unittest.TestCase):
    def test_fixed_denominator_and_threshold(self):
        logs = make_logs()
        self.assertEqual(score.score(logs)["verifiedFirstAttempts"], 1000)
        for app, total, passes in [("textedit", 400, True), ("chrome", 100, False)]:
            logs[app] = logs[app].replace("outcome=exact stage=delivery attempts=1 accepted=true readback_ns=1000 reason=none",
                                         "outcome=abstained stage=capture attempts=0 accepted=false readback_ns=0 reason=refused", 1)
            logs[app] = logs[app].replace(f"exact={total} ", f"exact={total-1} ", 1)
            result = score.score(logs)
            self.assertEqual(result["metTarget"], passes)
            self.assertEqual(len(result["applications"][app]["nonexact"]), 1)

    def test_no_success_from_incomplete_or_inconsistent_rows(self):
        valid = make_logs()
        for old, new in (("trial=402 ", "trial=401 "), ("trial=402 ", "lost=402 "), ("attempts=1", "attempts=0"),
                         ("accepted=true", "accepted=false"), ("settled=true", "settled=false"),
                         ("readback_ns=1000", "readback_ns=0"), ("role=input", "role=editable"),
                         ("study=complete", "study=stopped"), ("sibling_unchanged=true", "sibling_unchanged=false"),
                         ("closed_own_process=true", "closed_own_process=false"), ("exact=100 ", "exact=99 ")):
            with self.subTest(old=old), self.assertRaises(ValueError):
                score.score({**valid, "chrome": valid["chrome"].replace(old, new, 1)})
        with self.assertRaises(ValueError):
            score.score({"chrome": valid["chrome"]})

    def test_timing_does_not_override_uncertain_outcome(self):
        logs = make_logs()
        logs["textedit"] = logs["textedit"].replace("outcome=exact", "outcome=uncertain", 1)
        logs["textedit"] = logs["textedit"].replace("accepted=true", "accepted=false", 1)
        logs["textedit"] = logs["textedit"].replace("reason=none", "reason=interrupted", 1)
        logs["textedit"] = logs["textedit"].replace("exact=400 ", "exact=399 ", 1)
        result = score.score(logs)
        self.assertEqual(result["verifiedFirstAttempts"], 999)
        self.assertEqual(result["applications"]["textedit"]["nonexact"][0][2], "uncertain")
