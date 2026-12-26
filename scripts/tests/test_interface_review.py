"""Check gallery evidence without opening applications or using the screen."""

import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

source = Path(__file__).resolve().parents[2] / "tools/InterfaceReview/review.py"
spec = importlib.util.spec_from_file_location("interface_review", source)
review = importlib.util.module_from_spec(spec)
spec.loader.exec_module(review)


class InterfaceReviewTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.rows = []
        for suffix, position in (("top", 0), ("middle-1", 378), ("bottom", 755)):
            frame = self.folder / f"light-meeting-sidebar-recovery-220-{suffix}.png"
            frame.write_bytes(suffix.encode())
            self.rows.append(dict(name=frame.name, sha256=review.digest(frame), scrollSteps=2,
                                  scrollExtent=755, scrollOffset=position))

    def check(self):
        (self.folder / "manifest.json").write_text(json.dumps(self.rows))
        return review.checked_frames(self.folder)

    def test_full_range_including_a_rounded_intermediate_position(self):
        self.assertEqual(self.check(), self.rows)

    def test_scroll_origin_and_initial_estimate_do_not_count_as_the_bottom(self):
        for position in (0, 491):
            with self.subTest(position=position), self.assertRaises(ValueError):
                self.rows[-1]["scrollOffset"] = position
                self.check()

    def test_rounding_does_not_accept_the_origin_for_a_short_scroll(self):
        for row in self.rows:
            row.update(scrollExtent=2, scrollOffset=0)
        with self.assertRaises(ValueError):
            self.check()

    def test_range_must_match_across_frames(self):
        self.rows[-1].update(scrollExtent=491, scrollOffset=491)
        with self.assertRaises(ValueError):
            self.check()

    def test_copied_first_position_cannot_count_as_an_intermediate_frame(self):
        self.rows[1]["scrollOffset"] = 0
        with self.assertRaises(ValueError):
            self.check()

    def test_no_accessibility_or_only_the_host_is_insufficient(self):
        with self.assertRaisesRegex(ValueError, "Incomplete local accessibility"):
            review.check_accessibility(self.rows)
        self.rows[0]["accessibilityElementsChecked"] = 1
        with self.assertRaisesRegex(ValueError, "Invalid local hierarchy"):
            review.check_accessibility(self.rows)
