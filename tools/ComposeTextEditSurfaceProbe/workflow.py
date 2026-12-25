"""Launch a fresh signed or unsigned development probe for each storage phase."""

import os
from pathlib import Path
import re
import subprocess
import sys
import wave


def synthesize(directory, name, text):
    audio_path = directory / (name + ".wav")
    samples = directory / (name + ".pcm")
    subprocess.run(
        ["/usr/bin/say", "-v", "Samantha", "-r", "155", "-o", str(audio_path),
         "--data-format=LEI16@16000", text],
        check=True, stdin=subprocess.DEVNULL,
    )
    with wave.open(str(audio_path)) as audio:
        if (audio.getnchannels(), audio.getsampwidth(), audio.getframerate()) != (1, 2, 16000):
            raise ValueError("Unexpected synthetic speech format")
        data = audio.readframes(audio.getnframes())
        if not data or len(data) > 30 * 32000:
            raise ValueError("Unexpected synthetic speech length")
        with samples.open("xb") as output:
            output.write(data)


def main():
    if os.getenv("CADENCE_ALLOW_TEXTEDIT_FOCUS") != "1" or len(sys.argv) != 4:
        raise SystemExit("Use run.sh with explicit desktop consent.")
    binary, directory, route = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), sys.argv[3]
    if route not in ("menu", "voice", "refine", "timeout"):
        raise SystemExit("Unknown review route")
    if (binary != Path(__file__).resolve().parents[2] / "Build/ComposeRoadmap/U17-textedit-surface/compose-textedit-probe"
            or directory.parent != Path("/private/tmp")
            or not re.fullmatch(r"cadence-compose-textedit\.[A-Za-z0-9]{6}", directory.name)
            or directory.stat().st_uid != os.getuid() or directory.stat().st_mode & 0o777 != 0o700):
        raise SystemExit("Invalid isolated fixture")
    scripts = {"pilot": "Draft a short update for the client. Thursday, actually Friday. Don’t promise a launch."}
    if route == "voice":
        scripts["recover"] = "Cadence, recover my draft."
    if route == "refine":
        scripts["shorter"] = "Shorter."
    key = os.urandom(32)
    try:
        for name, text in scripts.items():
            synthesize(directory, name, text)
        for phase in ("save", "forget", route):
            mode = "--workflow-" + phase
            print("starting=" + phase, flush=True)
            result = subprocess.run(
                ["/usr/bin/sandbox-exec", "-p", '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))',
                 str(binary), str(directory / "Synthetic.txt"), mode],
                input=key, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=120,
            )
            lines = result.stdout.decode("utf-8", "replace").splitlines()
            for line in lines:
                if re.fullmatch(r"(?:[a-z_]+=(?:true|false) ?)+", line) or re.fullmatch(
                    r"status=failed reason=[A-Za-z]+(?: (?:stage|category|readback)=[A-Za-z0-9_.]+)*", line
                ):
                    print(line, flush=True)
            if result.returncode or lines.count("status=passed phase=" + mode) != 1:
                raise SystemExit("Workflow stopped at " + phase + " with exit " + str(result.returncode))
        print("status=passed processes=3 route=" + route)
    finally:
        for name in scripts:
            for suffix in (".wav", ".pcm"):
                (directory / (name + suffix)).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
