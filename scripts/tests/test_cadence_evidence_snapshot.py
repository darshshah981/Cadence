"""Offline checks of immutable release evidence. Only disposable fixtures are used."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import cadence_evidence_snapshot as evidence


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="cadence-evidence-test-")
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.output = self.root / "output" / "manifest.json"
        self.output.parent.mkdir()
        self.tree = self.root / "private-name"
        self.tree.mkdir()
        self.item = self.tree / "private-result"
        self.item.write_bytes(b"ok")
        self.template = {"generatedAtMinuteUTC": "2026-01-02T12:34:00Z", "finalDecision": "NOT_RUN"}

    def seal(self, specs=None, *, verify=False, scan=lambda paths: None, validate=lambda: None):
        return evidence.seal(self.output, self.template, specs if specs is not None else ["ui=" + str(self.tree)],
                             verify=verify, scan=scan, validate=validate)

    def test_write_once_and_verify_same_bytes_without_retaining_filenames(self):
        result = self.seal()
        original = self.output.read_bytes()
        self.assertEqual(result, hashlib.sha256(original).hexdigest())
        self.assertEqual(stat.S_IMODE(self.output.stat().st_mode), 0o444)
        self.assertNotIn(b"private-", original)
        self.assertEqual(json.loads(original)["finalDecision"], "NOT_RUN")
        self.template["generatedAtMinuteUTC"] = "2026-03-04T12:34:00Z"
        self.assertEqual(result, self.seal(verify=True))
        with self.assertRaises(SystemExit):
            self.seal()
        self.item.write_bytes(b"different")
        with self.assertRaises(SystemExit):
            self.seal(verify=True)
        self.assertEqual(self.output.read_bytes(), original)

    def test_no_manifest_after_rejected_scan_or_a_changed_input(self):
        def refuse(_):
            raise SystemExit("rejected")

        def mutate(_):
            self.item.write_bytes(b"changed")

        def replace_staging(paths):
            replacement = Path(paths[0])
            replacement.unlink()
            replacement.write_bytes(b"not scanned")

        for scan in (refuse, mutate, replace_staging):
            with self.subTest(scan=scan.__name__), self.assertRaises(SystemExit):
                self.seal(scan=scan)
            self.assertEqual(list(self.output.parent.iterdir()), [])
        with self.assertRaises(SystemExit):
            self.seal(validate=lambda: refuse([]))
        self.assertFalse(self.output.exists())

    def test_concurrent_destination_wins_without_replacement(self):
        with self.assertRaises(FileExistsError):
            self.seal(validate=lambda: self.output.write_bytes(b"winner"))
        self.assertEqual(self.output.read_bytes(), b"winner")

    def test_label_order_is_stable_and_aliases_cannot_shadow_each_other(self):
        left, right = "alpha=" + str(self.tree), "beta=" + str(self.item)
        for invalid in ([left, left], [left, "ALPHA=" + str(self.item)], ["bad label=" + str(self.item)],
                        ["recursive=" + str(self.root)], ["escape=" + str(self.tree / ".." / self.tree.name)]):
            with self.subTest(invalid=invalid), self.assertRaises(SystemExit):
                self.seal(invalid)
        self.seal([left, right])
        self.seal([right, left], verify=True)

    def test_directory_hash_accounts_for_boundaries_and_empty_folders(self):
        initial = evidence.tree_digest(self.tree)
        (self.tree / "empty").mkdir()
        self.assertNotEqual(initial, evidence.tree_digest(self.tree))
        (self.tree / "empty").rmdir()
        self.assertEqual(initial, evidence.tree_digest(self.tree))
        before = self.tree / "a"
        before.write_bytes(b"one")
        second = self.tree / "b"
        second.write_bytes(b"two")
        split = evidence.tree_digest(self.tree)
        second.unlink()
        before.write_bytes(b"oneb\0two")
        self.assertNotEqual(split, evidence.tree_digest(self.tree))

    def test_symlinked_directories_files_and_pipes_are_not_evidence(self):
        link = self.tree / "link"
        for target in (self.tree, self.item):
            link.symlink_to(target)
            with self.assertRaises(SystemExit):
                self.seal()
            link.unlink()
        os.mkfifo(link)
        with self.assertRaises(SystemExit):
            self.seal()
        self.assertFalse(self.output.exists())

    def test_dogfood_allows_only_counts_and_fixed_categories(self):
        for value in ({"actionsTotal": -1}, {"workdays": True}, {"incidentCodes": ["unbounded free text"]},
                      {"actionsTotal": 9, "actionsGeneral": 2, "actionsMessaging": 1, "actionsCoding": 1},
                      {"notes": "unapproved"}, {"incidentCodes": {"extra": True}}, [], {}):
            self.item.write_text(json.dumps(value))
            with self.subTest(value=value), self.assertRaises(SystemExit):
                self.seal(["DogFood=" + str(self.item)])
        self.item.write_text('{"workdays": 1, "workdays": 2}')
        with self.assertRaises(SystemExit):
            self.seal(["dogfood=" + str(self.item)])
        with self.assertRaises(SystemExit):
            self.seal(["dogfood=" + str(self.tree)])
        self.item.write_text('{"workdays": 2, "actionsTotal": 1, "incidentCodes": ["lostDraft"]}')
        self.seal(["dogfood=" + str(self.item)])


    def test_workday_arithmetic_does_not_approve_a_release_or_silently_drop_incidents(self):
        record = dict(actionsTotal=40, workdays=5, slackTasks=20, certifiedClaudeCodeTasks=20,
                      respondOrEditTasks=6, atMostLightEditTasks=36, incidentCodes=[])

        def review(**changes):
            return evidence.review_workdays(json.dumps(dict(record, **changes)))

        self.assertEqual(review(), dict(coverage="reported", misses=[], releaseDecision="NOT_RUN",
                                        atMostLightEditFraction=[36, 40]))
        for field, value in (("workdays", 4), ("slackTasks", 19), ("certifiedClaudeCodeTasks", 19),
                             ("respondOrEditTasks", 5), ("atMostLightEditTasks", 35)):
            with self.subTest(field=field):
                self.assertEqual(review(**{field: value})["misses"], [field])
        self.assertEqual(review(actionsTotal=41)["misses"], ["atMostLightEditTasks"])
        self.assertEqual(review(incidentCodes=["lostDraft"])["misses"], ["criticalIncident"])
        incomplete = evidence.review_workdays('{"workdays":5,"actionsTotal":40,"incidentCodes":["privacyIncident"]}')
        self.assertEqual(incomplete, dict(coverage="incomplete", misses=["criticalIncident"], releaseDecision="NOT_RUN"))
        for changes in ({"slackTasks": 21}, {"respondOrEditTasks": 41}, {"atMostLightEditTasks": True},
                        {"workdays": 41}, {"incidentCodes": None}, {"incidentCodes": ["lostDraft", "lostDraft"]}):
            with self.subTest(changes=changes), self.assertRaises(SystemExit):
                review(**changes)
        for field in record:
            with self.subTest(missing=field), self.assertRaises(SystemExit):
                evidence.review_workdays(json.dumps({k: v for k, v in record.items() if k != field}))
        self.item.write_text(json.dumps(record))
        self.seal(["dogfood=" + str(self.item)])
        self.seal(["dogfood=" + str(self.item)], verify=True)
        self.item.write_text(json.dumps(dict(record, incidentCodes=["environmentSwitch"])))
        with self.assertRaises(SystemExit):
            self.seal(["dogfood=" + str(self.item)], verify=True)


# Run the actual shell collector and privacy scanner. Replace only the system
# image, signature and ticket clients. No signing key or mounted disk is used.
CLIENT = r'''
import os, plistlib, shutil, sys
from pathlib import Path

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
fault = os.environ.get("FAULT", "")
if tool == "hdiutil":
    if args[0] == "verify":
        assert Path(args[1]).read_bytes() == b"candidate"
    elif args[0] == "attach":
        assert "-readonly" in args and "-nobrowse" in args
        folder = Path(args[args.index("-mountpoint") + 1])
        assert folder.parent.resolve() == Path(os.environ["TMPDIR"]).resolve()
        app = folder / "Cadence.app/Contents"
        (app / "MacOS").mkdir(parents=True)
        binary = app / "MacOS/Cadence"
        binary.write_bytes(b"executable")
        binary.chmod(0o700)
        data = dict(CFBundleDisplayName="Cadence", CFBundleIdentifier="com.darshshah.Cadence",
                    CFBundleExecutable="Cadence", CFBundlePackageType="APPL",
                    CadenceSourceCommit="0" * 40 if fault == "source" else os.environ["FIXTURE_COMMIT"])
        (app / "Info.plist").write_bytes(plistlib.dumps(data))
    elif args[0] == "detach":
        folder = Path(args[1])
        assert folder.parent.resolve() == Path(os.environ["TMPDIR"]).resolve()
        shutil.rmtree(folder / "Cadence.app")
        if fault == "drift":
            Path(os.environ["DMG"]).write_bytes(b"different")
    else:
        raise AssertionError()
elif tool == "codesign":
    assert "--verify" in args and "--strict" in args
    image = args[-1].endswith(".dmg")
    assert ("--deep" in args) == (not image)
    if fault == ("image" if image else "app"):
        raise SystemExit(1)
elif tool == "xcrun":
    assert args[:2] == ["stapler", "validate"]
    if fault == "ticket":
        raise SystemExit(1)
elif tool == "spctl":
    if "open" in args:
        assert "context:primary-signature" in args
    else:
        assert "execute" in args
    if fault == "gatekeeper":
        raise SystemExit(1)
else:
    raise AssertionError()
'''


@unittest.skipUnless(sys.platform == "darwin", "requires macOS plist tools")
class CollectorTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="cadence-collector-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.project = self.root / "temporary repository"
        scripts = self.project / "scripts"
        clients = self.root / "clients"
        scratch = self.root / "scratch"
        corpus = self.project / "CadenceTests/Fixtures/AdaptiveScribe"
        for directory in (scripts, clients, scratch, corpus):
            directory.mkdir(parents=True)
        for script in ("collect_adaptive_scribe_evidence.sh", "verify_scribe_privacy_canaries.sh",
                       "verify_release_identity.sh", "verify_distribution_signature.sh", "cadence_evidence_snapshot.py",
                       "scan_compressed_evidence.py"):
            shutil.copy2(SCRIPTS / script, scripts / script)
        for filename in ("manifest.json", "quality-corpus.json"):
            (corpus / filename).write_text("{}")
        for tool in ("hdiutil", "spctl", "codesign", "xcrun"):
            target = clients / tool
            target.write_text(f"#!{sys.executable}\n" + CLIENT)
            target.chmod(0o700)
        self.dmg = self.root / "Cadence.dmg"
        self.artifact = self.root / "aggregate only"
        self.artifact.write_bytes(b"synthetic")
        self.output = self.root / "output" / "manifest.json"
        self.env = dict(PATH=f"{clients}:/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(self.root),
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null", TMPDIR=str(scratch),
                        DMG=str(self.dmg), PYTHONDONTWRITEBYTECODE="1")
        for args in (["init", "-q"], ["add", "."],
                     ["-c", "user.email=sample@example.invalid", "-c", "user.name=Sample", "commit", "-qm", "fixture"]):
            subprocess.run(["git", *args], cwd=self.project, env=self.env, check=True, timeout=15)
        self.env["FIXTURE_COMMIT"] = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=self.project, env=self.env, text=True).strip()

    def collect(self, *, fault="", verify=False, success=False):
        self.dmg.write_bytes(b"candidate")
        command = ["scripts/collect_adaptive_scribe_evidence.sh", "--commit", self.env["FIXTURE_COMMIT"],
                   "--dmg", str(self.dmg), "--output", str(self.output.parent), "--artifact", "ui=" + str(self.artifact)]
        if verify:
            command.append("--verify")
        result = subprocess.run(command, env=dict(self.env, FAULT=fault), cwd=self.project,
                                timeout=45, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        self.assertEqual(list(Path(self.env["TMPDIR"]).glob("cadence-evidence.*")), [])

    def test_collection_and_verification_require_identical_inputs_and_never_pass_gates(self):
        self.collect(success=True)
        original = self.output.read_bytes()
        manifest = json.loads(original)
        self.assertEqual(manifest["embeddedSourceCommit"], self.env["FIXTURE_COMMIT"])
        self.assertEqual(manifest["signedCodeIdentity"]["executableSHA256"],
                         hashlib.sha256(b"executable").hexdigest())
        self.assertEqual(manifest["releaseDMGSHA256"], hashlib.sha256(b"candidate").hexdigest())
        self.assertEqual(manifest["finalDecision"], "NOT_RUN")
        self.assertEqual(manifest["evidenceArtifacts"], [{
            "label": "ui", "kind": "file", "sha256": hashlib.sha256(self.artifact.read_bytes()).hexdigest(),
        }])
        self.assertEqual(manifest["gates"], {
            "deterministicPRGates": "NOT_RECORDED",
            "signedCandidateGate": "NOT_RUN",
            "liveOpenAIDirectGate": "NOT_RUN",
            "liveOpenRouterGate": "NOT_RUN",
            "liveDeepSeekGate": "NOT_RUN",
            "realAppGate": "NOT_RUN",
            "accessibilityGate": "NOT_RUN",
            "privacyGate": "NOT_RUN",
            "fiveWorkdayDogfoodGate": "NOT_RUN",
        })
        self.collect(verify=True, success=True)
        self.collect()
        self.artifact.write_bytes(b"changed")
        self.collect(verify=True)
        self.assertEqual(self.output.read_bytes(), original)

    def test_no_manifest_on_wrong_source_failed_identity_ticket_drift_or_privacy(self):
        for fault in ("source", "app", "image", "ticket", "gatekeeper", "drift"):
            with self.subTest(fault=fault):
                self.collect(fault=fault)
                self.assertFalse(self.output.exists())
        self.artifact.write_bytes(b"SCRIBE_TRANSCRIPT_CANARY_74A9")
        self.collect()
        self.assertFalse(self.output.exists())
