#!/usr/bin/env python3
"""Prove a saved correction crosses two signed Cadence Debug lifetimes.

Run from a checkout with resolved Swift packages and local development signing.
Only a private synthetic document and a disposable encryption fixture are used.
The driver does not install the app or use a personal memory registry.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
TEST = "signedApplicationReopensOnlyTheConfirmedCorrection()"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True, stderr=subprocess.STDOUT)


def revision():
    return "unknown" if output("git", "status", "--porcelain").strip() else output(
        "git", "rev-parse", "HEAD"
    ).strip()


def signature(app, source):
    require(app.is_dir() and not app.is_symlink(), "Missing Debug app")
    output("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    info = output("/usr/bin/codesign", "--display", "--verbose=4", app).splitlines()
    require(any(line.startswith("Authority=Apple Development:") for line in info),
            "Expected a development signature")
    metadata = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(metadata.get("CadenceSourceCommit") == source, "Unexpected app revision")
    require(metadata.get("CFBundleIdentifier") == "com.darshshah.Cadence.debug",
            "Unexpected application identity")
    return next(line for line in info if line.startswith("CDHash="))


def wait_for_exit(pid):
    require(pid > 1, "Invalid signed host PID")
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.2)
    raise RuntimeError("Signed test host was still running after the test")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", action="store_true", required=True,
                        help="Build and run two signed macOS test hosts")
    parser.parse_args()
    parent = ROOT / "Build/ComposeRoadmap/signed-reopen"
    parent.mkdir(parents=True, exist_ok=True)
    results = Path(tempfile.mkdtemp(prefix="run.", dir=parent))
    print(f"Signed relaunch results in {results}", flush=True)
    derived = Path(os.environ.get("CADENCE_INTEGRATION_DERIVED_DATA", parent / "DerivedData")).resolve()
    app = derived / "Build/Products/Debug/Cadence Debug.app"
    source = revision()
    print(f"Source revision {source}", flush=True)
    args = [
        "-project", "Cadence.xcodeproj", "-scheme", "Cadence", "-configuration", "Debug",
        "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", derived,
        "-jobs", "3", "-parallel-testing-enabled", "NO",
        "-disableAutomaticPackageResolution", "-skipPackageUpdates",
        "COMPILER_INDEX_STORE_ENABLE=NO", "ONLY_ACTIVE_ARCH=YES",
        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_REQUIRED=YES",
        "CODE_SIGN_IDENTITY=Apple Development", "DEVELOPMENT_TEAM=P3MT7UXJ5N",
        f"CADENCE_SOURCE_COMMIT={source}",
    ]
    if os.environ.get("CADENCE_TEST_CACHE"):
        args += ["-clonedSourcePackagesDirPath", Path(os.environ["CADENCE_TEST_CACHE"]).resolve()]

    def xcode(action, label, extra=(), variables=None):
        log = results / f"{label}.log"
        env = {key: value for key, value in os.environ.items()
               if not key.startswith(("TEST_RUNNER_CADENCE_", "CADENCE_REOPEN_", "CADENCE_EVAL_"))}
        env.update(variables or {})
        with log.open("x") as handle:
            process = subprocess.run(["/usr/bin/xcodebuild", action, *args, *extra], cwd=ROOT,
                                     env=env, stdout=handle, stderr=subprocess.STDOUT, check=False)
        require(process.returncode == 0, f"{label} failed, see {log}")
        return log

    xcode("build-for-testing", "build")
    fingerprint = signature(app, source)
    suffix = uuid.uuid4().hex
    fixture = Path("/tmp").resolve() / f"cadence-signed-reopen.{suffix}"
    fixture.mkdir(mode=0o700)
    pids = set()
    try:
        (fixture / "Update.txt").write_bytes(b"Synthetic Cadence relaunch fixture\n")
        for phase in ("save", "reopen"):
            bundle = results / f"{phase}.xcresult"
            log = xcode("test-without-building", phase, [
                f"-only-testing:CadenceTests/ScribeCoordinatorTests/{TEST}",
                "-resultBundlePath", bundle,
            ], {
                "TEST_RUNNER_CADENCE_EVAL_SIGNED_REOPEN": "1",
                "TEST_RUNNER_CADENCE_REOPEN_PHASE": phase,
                "TEST_RUNNER_CADENCE_REOPEN_SUFFIX": suffix,
                "TEST_RUNNER_CADENCE_REOPEN_APP": str(app),
                "TEST_RUNNER_CADENCE_REOPEN_REVISION": source,
            })
            summary = json.loads(output("xcrun", "xcresulttool", "get", "test-results",
                                        "summary", "--path", bundle))
            require((summary["result"], summary["totalTestCount"], summary["passedTests"],
                     summary["failedTests"], summary["skippedTests"]) == ("Passed", 1, 1, 0, 0),
                    f"{phase} must have exactly one passing test and no skips")
            contents = log.read_text()
            require(f"Test {TEST} passed" in contents, f"{phase} ran the wrong test")
            require(f"Signed product checks {phase} passed." in contents,
                    f"{phase} did not finish offline provider and History checks")
            pid = int((fixture / f"{phase}.pid").read_text())
            require(pid not in pids, "Expected a fresh Cadence process")
            wait_for_exit(pid)
            pids.add(pid)
            require(signature(app, source) == fingerprint, "The signed app changed across phases")
            print(f"{phase} passed, signed Cadence process exited", flush=True)
        require(revision() == source, "Checkout changed during the run")
    finally:
        shutil.rmtree(fixture)
    print("Signed memory relaunch passed in two distinct processes.")


if __name__ == "__main__":
    main()
