"""Negative controls for the independent recording and interval readers."""

from pathlib import Path
import struct
import tempfile
import unittest

from measure import check_caf, summarize, COUNTERS, PHASES


def chunk(kind, data):
    return struct.pack(">4sq", kind, len(data)) + data


class ReaderTests(unittest.TestCase):
    def test_reader_rejects_wrong_format_partial_or_changed_samples(self):
        cycle = struct.pack("<fff", 0, -.5, .25)
        header = b"caff\0\1\0\0"
        desc = chunk(b"desc", struct.pack(">d4sIIIII", 16000, b"lpcm", 3, 4, 1, 1, 32))
        data = chunk(b"data", struct.pack(">I", 1) + cycle * 2)
        good = header + desc + chunk(b"free", b"\0" * 100) + data
        with tempfile.TemporaryDirectory() as directory:
            file = Path(directory) / "synthetic.caf"
            file.write_bytes(good)
            self.assertEqual(check_caf(file, cycle)["frames"], 6)
            self.assertEqual(check_caf(file, cycle)["edit_count"], 1)
            for bad in [good[:-1], good[:-1] + b"\0", good + data,
                        header + desc + desc + data, header + desc + chunk(b"data", b"\0" * 8),
                        good.replace(b"lpcm", b"flac"), good.replace(b"caff", b"WAVE")]:
                file.write_bytes(bad)
                with self.assertRaises(ValueError):
                    check_caf(file, cycle)

    def test_missing_busy_or_final_evidence_never_counts_as_success(self):
        samples = [{"phase": "launch", "elapsed_ns": 0, **dict.fromkeys(COUNTERS, 0)}]
        for index, state in enumerate(PHASES, start=1):
            value = {"capture": 3, "recapture": 3, "recovered": 128000, "rested": 128000}.get(state, 0)
            samples.append({"phase": state, "elapsed_ns": index * 10, "count": value,
                            **dict.fromkeys(COUNTERS, index)})
        stats, _ = summarize(samples, True)
        self.assertEqual(stats["meeting"]["cpu_ns"], 3)
        for key in ["capture", "recapture", "recovered", "rested"]:
            with self.assertRaises(ValueError):
                summarize([{**s, "count": 0} if s["phase"] == key else s for s in samples], True)
        with self.assertRaises(ValueError):
            summarize(samples[:-1], True)
        with self.assertRaises(ValueError):
            summarize(samples[:-1] + [{**samples[-1], "cpu_ns": 0}], True)


if __name__ == "__main__":
    unittest.main()
