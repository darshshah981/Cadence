"""Reader controls only. This file does not launch a process or request a crash."""
import base64
import json
import unittest
from urllib.parse import quote

import crash_report


class CrashEvidenceTests(unittest.TestCase):
    marker = "Private fixture 🔵"

    def setUp(self):
        self.body = {"procName": "TestHelper", "pid": 4321, "exception": {"signal": "SIGABRT"},
                     "usedImages": [{"name": "TestHelper", "uuid": "A123"},
                                    {"name": "Cadence Debug.debug.dylib", "uuid": "B456"}]}

    def inspect(self, body):
        data = b'{"bug_type":"309"}\n' + json.dumps(body).encode()
        return crash_report.inspect(data, name="TestHelper", pid=4321, executable_uuid="a123",
                                    library_uuid="b456", markers=[self.marker])

    def test_matches_only_crashing_binary_and_exact_application_library(self):
        result = self.inspect(self.body)
        self.assertTrue(result["bothImagesMatched"] and result["processAndSignalMatched"])
        self.assertEqual(set(result), {"bothImagesMatched", "processAndSignalMatched", "bytes", "sha256", "loadedImages"})
        for change in [{"pid": 1234}, {"procName": "other"}, {"exception": {"signal": "SIGTERM"}},
                       {"usedImages": self.body["usedImages"][:1]}, {"usedImages": self.body["usedImages"] * 2},
                       {"usedImages": self.body["usedImages"] + [{"name": "unrelated", "uuid": "X"}],
                        "pid": True}]:
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                self.inspect({**self.body, **change})
        self.body["usedImages"][1]["uuid"] = "wrong"
        with self.assertRaises(RuntimeError):
            self.inspect(self.body)

    def test_nested_escaped_percent_and_base64_markers_are_refused(self):
        for value in [self.marker, quote(self.marker), base64.b64encode(self.marker.encode()).decode(),
                      base64.b64encode(self.marker.encode("utf-16be")).decode()]:
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                self.inspect({**self.body, "extra": [{"nested": value}]})
        for encoding in ["utf-8", "utf-16le", "utf-16be"]:
            with self.subTest(encoding=encoding), self.assertRaises(RuntimeError):
                crash_report.scan(self.marker.encode(encoding), [self.marker])

    def test_truncated_header_cannot_pass(self):
        with self.assertRaises(RuntimeError):
            crash_report.inspect(b'{"bug_type":"309"}', name="TestHelper", pid=4321,
                                 executable_uuid="a123", library_uuid="b456", markers=[self.marker])
