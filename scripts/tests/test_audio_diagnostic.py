"""Exercise the diagnostic wrapper with isolated process and playback substitutes."""

from pathlib import Path
import os
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "script" / "build_and_run.sh"


class SystemAudioWrapperTests(unittest.TestCase):
    def invoke(self, result, *, configuration="Debug"):
        with tempfile.TemporaryDirectory(prefix="Cadence smoke ") as tmp:
            root = Path(tmp)
            scripts = root / "script"
            scripts.mkdir()
            clients = root / "bin"
            clients.mkdir()
            private = root / "private results"
            private.mkdir()
            log = root / "operations"

            # Only redirect the fixed LaunchServices path. No installed app,
            # system audio or real signing settings can be reached by this run.
            source = SCRIPT.read_text()
            diagnostic = source.split("  --audio-smoke|audio-smoke)", 1)[1].split("    ;;", 1)[0]
            self.assertNotIn("stop_app", diagnostic)
            self.assertNotIn("install_app", diagnostic)
            self.assertEqual(diagnostic.count("/usr/bin/open "), 1)
            wrapper = scripts / SCRIPT.name
            wrapper.write_text(source.replace("/usr/bin/open ", "fixture_open "))
            for name, body in {
                "pkill": 'echo forbidden >> "$EVENTS"; exit 80',
                "ditto": 'echo forbidden >> "$EVENTS"; exit 80',
                "sleep": "exit 0",
                "xcodebuild": 'echo build >> "$EVENTS"',
                "fixture_open": """
set -eu
echo launch >> "$EVENTS"
[[ "$#" == 7 && "$1" == -n && "$2" == -g && "$3" == --stdout ]]
[[ "$4" == "$TMPDIR"/cadence-smoke.*/report && -f "$4" && ! -L "$4" ]]
[[ "$5" == "$DERIVED_DATA_PATH/Build/Products/Debug/Cadence Debug.app" ]]
[[ "$6" == --args && "$7" == --cadence-system-audio-smoke ]]
[[ "$(stat -f '%Lp' "$4")" == 600 && "$(stat -f '%Lp' "$(dirname "$4")")" == 700 ]]
printf '%s\\n' "$OUTCOME" > "$4"
""",
            }.items():
                client = clients / name
                client.write_text("#!/bin/bash\n" + body + "\n")
                client.chmod(0o700)
            env = dict(PATH=f"{clients}:/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(root),
                       DERIVED_DATA_PATH=str(root / "build folder"), CONFIGURATION=configuration,
                       TMPDIR=str(private), EVENTS=str(log), OUTCOME=result)
            outcome = subprocess.run(["/bin/bash", wrapper, "--audio-smoke"], cwd=root, env=env,
                                     text=True, capture_output=True, timeout=15)
            self.assertEqual(list(private.iterdir()), [])
            self.assertEqual(log.read_text().splitlines() if log.exists() else [],
                             ["build", "launch"] if configuration == "Debug" else [])
            return outcome

    def test_positive_frames_from_the_isolated_child(self):
        outcome = self.invoke("frames=320 speechDetected=true")
        self.assertEqual(outcome.returncode, 0, outcome.stderr)
        self.assertEqual(outcome.stdout.strip(), "frames=320 speechDetected=true")

    def test_missing_invalid_and_zero_counts_never_pass_or_echo_diagnostics(self):
        for receipt in ("", "error=private-example", "frames=0 speechDetected=true",
                        "frames=100 speechDetected=private-example"):
            with self.subTest(receipt=receipt):
                outcome = self.invoke(receipt)
                self.assertNotEqual(outcome.returncode, 0)
                self.assertNotIn("private-example", outcome.stdout + outcome.stderr)

    def test_release_refuses_before_build_or_launch(self):
        outcome = self.invoke("frames=320 speechDetected=true", configuration="Release")
        self.assertNotEqual(outcome.returncode, 0)
        self.assertIn("Debug", outcome.stderr)


if __name__ == "__main__":
    unittest.main()
