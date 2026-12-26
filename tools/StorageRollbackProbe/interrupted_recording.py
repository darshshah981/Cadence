"""Check recovery of accepted, synthetic PCM after an abrupt writer exit."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

from faults import compile_client, require


def recording_digest(case):
    audio = case / "audio"
    files = list(audio.iterdir())
    require(len(files) == 1 and files[0].suffix == ".caf" and files[0].is_file()
            and not files[0].is_symlink(), "Expected one regular CAF")
    return hashlib.sha256(files[0].read_bytes()).hexdigest()


def check_case(root, client, library, chunks):
    nonce = str(uuid.uuid4()).upper()
    case = root / ("case-" + nonce)
    case.mkdir(mode=0o700)
    (case / ".fixture").write_text(nonce)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("DYLD_", "CADENCE_", "TEST_RUNNER_"))}
    env.update(HOME=str(case), CFFIXED_USER_HOME=str(case), TMPDIR=str(case) + "/")

    def run(phase):
        return subprocess.run([client, phase, nonce, library, str(chunks)], cwd=case, env=env,
                              timeout=45, check=False).returncode

    print("chunks", chunks, flush=True)
    require(run("write") == 77, "Writer did not exit at the agreed boundary")
    before = recording_digest(case)
    status = run("recover")
    after = recording_digest(case)
    print("unchanged", before == after, "sha256", before, flush=True)
    require(status == 0 and before == after, "Recovery failed or changed the audio")


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: interrupted_recording.py <Debug DerivedData> <40-character source commit>")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="cadence-recording-", dir="/private/tmp") as temporary:
        root = Path(temporary)
        client, library = compile_client(Path(sys.argv[1]).resolve(strict=True), sys.argv[2],
                                         root, source="InterruptedRecording.swift")
        failed = []
        for chunks in (1, 17, 600):
            try:
                check_case(root, client, library, chunks)
            except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
                failed.append(chunks)
                print("case_failed", chunks, type(error).__name__, flush=True)
        require(not failed, f"Failed chunk counts {failed}")
        print("Verified 3 writer exits and 197760 recovered samples")


if __name__ == "__main__":
    main()
