"""Exercise the real packaging script in a private repository without signing or a network."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
# Only the packaging clients are replaced. bash, git, plutil, PlistBuddy,
# shasum and the actual identity check run normally against temporary data.
FAKE_CLIENT = r'''
import json, os, plistlib, shutil, subprocess, sys
from pathlib import Path

args = sys.argv[1:]
tool = Path(sys.argv[0]).name
fault = os.environ["FAULT"]
root = Path(os.environ["FAKE_ROOT"])
assert Path.cwd().resolve() == root.resolve()
final = root / "Build/Release/Cadence.dmg"


def stage(name):
    with open(os.environ["EVENTS"], "a") as stream:
        stream.write(name + "\n")
    if fault == name + "-exit":
        raise SystemExit(12)
    if fault == name + "-dirty":
        (root / "input").write_text("changed")
    if fault == name + "-new":
        (root / "untracked").write_text("added")
    if fault == name + "-head":
        subprocess.run(["git", "commit", "--allow-empty", "-qm", "moved"], check=True)


def option(key):
    return Path(args[args.index(key) + 1])


if tool == "security":
    assert args[0] == "find-identity"
    print('  1) ' + '2' * 40 + ' "Developer ID Application: Other (X000000000)"')
    if fault != "other-team":
        print('  2) ' + '1' * 40 + ' "Developer ID Application: Sample (P3MT7UXJ5N)"')
elif tool == "xcodebuild":
    path = option("-archivePath") / "Products/Applications/Cadence.app"
    if args[0] == "archive":
        stage("archive")
        config = option("-xcconfig")
        assert config.stat().st_mode & 0o777 == 0o600
        assert "synthetic-client" in config.read_text()
        print("GOOGLE_OAUTH_CLIENT_SECRET = synthetic-private-field")
        executable = path / "Contents/MacOS/Cadence"
        executable.parent.mkdir(parents=True)
        marker = fault.removeprefix("debug-switch:") if fault.startswith("debug-switch:") else ""
        executable.write_bytes(b"fixture\0" + marker.encode() + b"\0end")
        executable.chmod(0o700)
        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        info = dict(CFBundleDisplayName="Cadence", CFBundleIdentifier="com.darshshah.Cadence",
                    CFBundleExecutable="Cadence", CFBundlePackageType="APPL",
                    CadenceSourceCommit="0" * 40 if fault == "identity" else commit,
                    CadenceGoogleOAuthClientID="synthetic-client")
        (path / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    else:
        assert args[0] == "-exportArchive"
        stage("export")
        options = plistlib.loads(option("-exportOptionsPlist").read_bytes())
        assert options["signingCertificate"] == "1" * 40
        shutil.copytree(path, option("-exportPath") / "Cadence.app")
elif tool == "codesign":
    obj = Path(args[-1])
    if "--sign" in args:
        stage("image-sign")
        assert obj.read_bytes() == b"image"
        assert "--timestamp" in args and args[args.index("--sign") + 1] == "1" * 40
        assert args[args.index("--identifier") + 1] == "com.darshshah.Cadence.dmg"
        obj.write_bytes(b"signed")
    else:
        assert "--verify" in args and "--strict" in args and "--all-architectures" in args
        requirement = next(arg for arg in args if arg.startswith("-R="))
        assert "P3MT7UXJ5N" in requirement and "anchor apple generic" in requirement
        assert "1.2.840.113635.100.6.1.13" in requirement
        if obj.name == "Cadence.app":
            stage("signature")
            assert "--deep" in args and 'identifier "com.darshshah.Cadence"' in requirement
        else:
            assert 'identifier "com.darshshah.Cadence.dmg"' in requirement
            assert obj.read_bytes() in (b"signed", b"stapled")
            stage("image-recheck" if obj.read_bytes() == b"stapled" else "image-verify")
elif tool == "ditto":
    shutil.copytree(args[0], args[1])
elif tool == "hdiutil":
    stage("image")
    assert not final.exists() and args[0] == "create"
    Path(args[-1]).write_bytes(b"image")
elif tool == "xcrun":
    if args[:2] == ["notarytool", "history"]:
        stage("history")
    elif args[:2] == ["notarytool", "submit"]:
        stage("submit")
        assert Path(args[2]).read_bytes() == b"signed" and not final.exists()
        assert "--wait" in args and args[args.index("--output-format") + 1] == "json"
        receipt = {"id": "75c0b6a1-3aff-4000-9fa0-459078269a9c", "status": "Accepted"}
        if fault == "invalid":
            receipt["status"] = "Invalid"
        elif fault == "pending":
            receipt["status"] = "In Progress"
        elif fault == "no-id":
            del receipt["id"]
        elif fault == "bad-id":
            receipt["id"] = "unbound"
        print("malformed" if fault == "malformed" else json.dumps(receipt))
    else:
        assert args[0] == "stapler" and args[1] in ("staple", "validate")
        stage(args[1])
        if args[1] == "staple":
            Path(args[2]).write_bytes(b"stapled")
        else:
            assert Path(args[2]).read_bytes() == b"stapled"
elif tool == "spctl":
    stage("gatekeeper")
    assert args[args.index("--context") + 1] == "context:primary-signature"
    assert not final.exists()
    if fault == "file":
        final.write_bytes(b"other")
    if fault == "directory":
        final.mkdir()
    if fault == "symlink":
        final.symlink_to(root / "absent")
    if fault == "altered":
        Path(args[-1]).write_bytes(b"changed")
    if fault == "replaced":
        Path(args[-1]).unlink()
        Path(args[-1]).symlink_to(root / "input")
else:
    raise AssertionError(tool)
'''


@unittest.skipUnless(sys.platform == "darwin", "requires macOS plist tools")
class IsolatedReleaseTests(unittest.TestCase):
    def rehearse(self, fault, *options, success=False):
        directory = tempfile.TemporaryDirectory(prefix="cadence-release-test-")
        self.addCleanup(directory.cleanup)
        base = Path(directory.name).resolve()
        root = base / "repository with spaces"
        scripts = root / "scripts"
        scripts.mkdir(parents=True)
        for script in ("package_release.sh", "verify_release_identity.sh", "verify_distribution_signature.sh"):
            shutil.copy2(SCRIPTS / script, scripts / script)
        (root / "input").write_text("original")
        (root / ".gitignore").write_text("Build/\n")
        files = base / "tmp"
        clients = base / "bin"
        home = base / "home"
        for folder in (files, clients, home):
            folder.mkdir()
        for client in ("security", "xcrun", "xcodebuild", "codesign", "ditto", "hdiutil", "spctl"):
            executable = clients / client
            executable.write_text(f"#!{sys.executable}\n" + FAKE_CLIENT)
            executable.chmod(0o700)
        events = base / "events"
        events.touch()
        env = dict(PATH=f"{clients}:/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR=str(files),
                   HOME=str(home), FAKE_ROOT=str(root), EVENTS=str(events), FAULT=fault,
                   GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null",
                   GOOGLE_OAUTH_CLIENT_ID="synthetic-client", PYTHONDONTWRITEBYTECODE="1")
        for args in (["init", "-q"], ["add", "."],
                     ["-c", "user.email=example@example.invalid", "-c", "user.name=Example", "commit", "-qm", "fixture"]):
            subprocess.run(["git"] + args, cwd=root, env=env, check=True, timeout=15)
        # Only the disposable repository can move during the simulated export.
        for key in ("GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"):
            env[key] = "Example"
            env[key.replace("NAME", "EMAIL")] = "example@example.invalid"
        outputs = root / "Build/Release"
        outputs.mkdir(parents=True)
        final = outputs / "Cadence.dmg"
        final.write_bytes(b"previous")
        if fault == "dirty":
            (root / "input").write_text("changed")
        result = subprocess.run(["/bin/bash", scripts / "package_release.sh", *options], cwd=root,
                                env=env, text=True, capture_output=True, timeout=45)
        notice = result.stdout + result.stderr
        self.assertEqual(result.returncode == 0, success, notice)
        self.assertNotIn("synthetic-private-field", notice)
        self.assertEqual(list(files.glob("cadence-release.*")), [])
        if fault in ("dirty", "other-team"):
            self.assertEqual(final.read_bytes(), b"previous")
        else:
            previous = list(outputs.glob("Previous.*/Cadence.dmg"))
            self.assertEqual(len(previous), 1, notice)
            self.assertEqual(previous[0].read_bytes(), b"previous")
            if fault == "file":
                self.assertEqual(final.read_bytes(), b"other")
            elif fault == "directory":
                self.assertTrue(final.is_dir())
                self.assertEqual(list(final.iterdir()), [])
            elif fault == "symlink":
                self.assertTrue(final.is_symlink())
                self.assertFalse(final.exists())
            elif success and not options:
                self.assertEqual(final.read_bytes(), b"stapled")
                self.assertFalse(final.is_symlink())
            else:
                self.assertFalse(os.path.lexists(final), notice)
        return events.read_text().splitlines(), list(outputs.glob("Candidate.*/Cadence-pending.dmg"))

    def test_acceptance_is_required_before_promotion(self):
        events, images = self.rehearse("accepted", success=True)
        self.assertEqual(events[-8:], ["image", "image-sign", "image-verify", "submit",
                                        "staple", "validate", "image-recheck", "gatekeeper"])
        self.assertEqual(images, [])

    def test_skip_stays_out_of_release_path(self):
        events, images = self.rehearse("skip", "--skip-notarization", success=True)
        self.assertNotIn("history", events)
        self.assertNotIn("submit", events)
        self.assertEqual(events[-2:], ["image-sign", "image-verify"])
        self.assertEqual([p.read_bytes() for p in images], [b"signed"])

    def test_other_team_or_failed_image_signing_never_reaches_submission(self):
        events, images = self.rehearse("other-team")
        self.assertEqual((events, images), ([], []))
        for phase in ("signature", "image-sign", "image-verify"):
            with self.subTest(phase=phase):
                events, _ = self.rehearse(phase + "-exit")
                self.assertEqual(events[-1], phase)
                self.assertNotIn("submit", events)

    def test_unaccepted_or_missing_receipt_never_reaches_stapling(self):
        for fault in ("submit-exit", "invalid", "pending", "no-id", "bad-id", "malformed"):
            with self.subTest(fault=fault):
                events, images = self.rehearse(fault)
                self.assertEqual(events[-1], "submit")
                self.assertEqual([p.read_bytes() for p in images], [b"signed"])

    def test_diagnostic_launch_arguments_stop_before_export(self):
        for switch in ("--scribe-fixture", "--cadence-system-audio-smoke", "--cadence-verify-token",
                       "--synthetic-meeting-load", "--recording-journey"):
            with self.subTest(switch=switch):
                events, images = self.rehearse("debug-switch:" + switch)
                self.assertEqual(events[-1], "archive")
                self.assertNotIn("export", events)
                self.assertEqual(images, [])

    def test_drift_or_wrong_archive_halts_pipeline(self):
        for fault, last in (("dirty", "history"), ("identity", "archive"),
                            ("archive-dirty", "archive"), ("export-new", "signature"),
                            ("image-head", "image"), ("gatekeeper-dirty", "gatekeeper")):
            with self.subTest(fault=fault):
                events, _ = self.rehearse(fault)
                self.assertEqual(events[-1], last)

    def test_failed_ticket_or_gatekeeper_leaves_only_candidate(self):
        for operation in ("staple", "validate", "image-recheck", "gatekeeper"):
            with self.subTest(operation=operation):
                events, images = self.rehearse(operation + "-exit")
                self.assertEqual(events[-1], operation)
                self.assertEqual(len(images), 1)

    def test_concurrent_creation_or_changed_image_refuses_promotion(self):
        for fault in ("file", "directory", "symlink", "altered", "replaced"):
            with self.subTest(fault=fault):
                events, images = self.rehearse(fault)
                self.assertEqual(events[-1], "gatekeeper")
                self.assertEqual(len(images), 1)
