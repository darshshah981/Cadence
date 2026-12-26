"""Exercise two actual Cadence storage implementations in disposable copies."""
import hashlib
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid


def snapshot(folder):
    files = {}
    for item in folder.rglob("*"):
        if item.is_symlink():
            raise RuntimeError("Unexpected link in fixture")
        if item.is_file():
            key = item.relative_to(folder)
            if key in (Path(".fixture"), Path("notes/.cadence-write.lock")):
                continue
            files[key] = hashlib.sha256(item.read_bytes()).hexdigest()
    return files


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


APP = "Cadence Debug.app"
PREVIOUS = "aed7e29a576757da56e97e7d2d62c0b609b964cb"
CANDIDATE = "1cd237d788896d5378d90d7b32cf7df42d026ee8"


def build_client(derived, dest, revision):
    products = derived / "Build/Products/Debug"
    app = products / APP
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == "com.darshshah.Cadence.debug" and
            info["CadenceSourceCommit"] == revision, "Use the two pinned Debug builds")
    binary = app / "Contents/MacOS/Cadence Debug.debug.dylib"
    require(binary.is_file() and not binary.is_symlink(), "Missing testable library")
    dest.mkdir(mode=0o700)
    # No app gets installed or launched. The helper loads its adjacent copy.
    shutil.copytree(app, dest / APP, symlinks=True)
    require(snapshot(app) == snapshot(dest / APP), "Bundle copy mismatch")
    flags = ["-D", "PREVIOUS_CADENCE"] if revision == PREVIOUS else []
    module = derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", *flags,
                    "-I", str(products), "-F", str(products / "PackageFrameworks"),
                    "-Xcc", "-fmodule-map-file=" + str(module),
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/" + APP + "/Contents/MacOS",
                    str(Path(__file__).with_name("Probe.swift").resolve()), str(binary),
                    "-o", str(dest / "probe")], timeout=90, check=True)
    print("built", revision, "bundle_members", len(snapshot(app)), flush=True)


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: rehearse.py <previous DerivedData> <candidate DerivedData>")
    old, new = (Path(path).resolve(strict=True) for path in sys.argv[1:])
    require(not os.path.samefile(old, new), "Two independent build directories are required")
    token = str(uuid.uuid4()).upper()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("DYLD_", "CADENCE_", "TEST_RUNNER_"))}

    def run(client, operation, location):
        # Restore the selected bundle next to its ABI-matched helper in a fresh directory.
        stage = location.parent / ("run-" + str(uuid.uuid4()))
        shutil.copytree(client, stage)
        require(snapshot(stage) == snapshot(client), "Restored build differs from its snapshot")
        for entry in location.iterdir():
            entry.rename(stage / entry.name)
        result = subprocess.run([str(stage / "probe"), operation, token], cwd=stage, env=env,
                                capture_output=True, text=True, timeout=30)
        for entry in stage.iterdir():
            if entry.name not in ("probe", APP):
                entry.rename(location / entry.name)
        require(snapshot(stage) == snapshot(client), "Probe altered the build")
        print("earlier" if client == earlier else "candidate", result.stdout.strip(), flush=True)
        require(result.returncode == 0 and "checked " + operation + " " in result.stdout,
                f"{operation} failed with status {result.returncode}")
        return result.stdout

    with tempfile.TemporaryDirectory(prefix="cadence-downgrade-") as folder:
        root = Path(folder).resolve()
        earlier, candidate = root / "earlier", root / "candidate"
        build_client(old, earlier, PREVIOUS)
        build_client(new, candidate, CANDIDATE)
        seed = root / "baseline"
        seed.mkdir(mode=0o700)
        (seed / ".fixture").write_text(token)
        run(earlier, "seed", seed)
        before = snapshot(seed)
        recordings = [k for k in before if k.suffix == ".caf"]
        require(len(recordings) == 1 and len(before) >= 4, "Incomplete baseline")
        recording = recordings[0]
        live = shutil.copytree(seed, root / "upgraded")
        run(candidate, "upgrade", live)
        current = snapshot(live)
        require(current[recording] == before[recording] and current[Path("writing.json")] == before[Path("writing.json")],
                "Upgrade changed audio or preferences")
        require(current[Path("history.json")] != before[Path("history.json")], "No upgraded history")
        run(candidate, "read", live)
        require(snapshot(live) == current, "Reopen rewrote upgraded state")
        protected = shutil.copytree(live, root / "protected")
        run(earlier, "read", live)
        reopened = snapshot(live)
        require(reopened.keys() == current.keys(), "Opening with the earlier reader added or removed a file")
        changed = [k for k in current if reopened[k] != current[k]]
        require(all(k.parts[0] == "notes" for k in changed), "Earlier read changed unrelated state")
        print("meeting_files_changed_on_older_read", len(changed))
        report = run(candidate, "after-older-read", live)
        fields = ("gap_marker", "timing_windows", "check_editor", "suffix_boundary")
        read_safe = not changed and all(f"{field} true" in report for field in fields)
        old_edits = shutil.copytree(protected, root / "older-edit")
        run(earlier, "resave", old_edits)
        observed = run(candidate, "resaved", old_edits)
        require(snapshot(old_edits)[recording] == before[recording], "Older client changed audio")
        write_safe = all(f"{field} true" in observed for field in fields)
        rolled_back = shutil.copytree(seed, root / "restored-earlier")
        run(earlier, "read", rolled_back)
        require(snapshot(rolled_back) == before == snapshot(seed), "Earlier restore failed")
        restored = shutil.copytree(protected, root / "restored-current")
        run(candidate, "read", restored)
        require(snapshot(restored) == current == snapshot(protected), "Current restore failed")
        print("exact_baseline_and_candidate_restores", True, "recording_bytes", (restored / recording).stat().st_size,
              "files_compared", len(before), len(current))
    require(not root.exists(), "Temporary copies still exist")
    print("isolated_restore=PASS disposable_tree_removed=true")
    print("direct_read=" + ("PASS" if read_safe else "FAIL"),
          "direct_resave=" + ("PASS" if write_safe else "FAIL"))
    if not read_safe or not write_safe:
        raise SystemExit(2)


if __name__ == "__main__":
    main()
