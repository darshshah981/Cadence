"""Bind two already-built local Debug checkouts to a privacy-safe reference record."""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess

BASE = "1a60cbe43180fe105c84e932e1d430a5fb27d4d3"
MODEL = Path("argmaxinc/whisperkit-coreml/openai_whisper-base.en")
TOKENIZER = Path("openai/whisper-base.en")
TOKENIZER_FILES = ("config.json", "tokenizer.json", "tokenizer_config.json")
SETTINGS = """
    ARCHS BUILD_VARIANTS CLANG_ENABLE_MODULES CODE_SIGNING_ALLOWED CONFIGURATION
    ENABLE_DEBUG_DYLIB ENABLE_TESTABILITY GCC_OPTIMIZATION_LEVEL MACOSX_DEPLOYMENT_TARGET
    NATIVE_ARCH_ACTUAL ONLY_ACTIVE_ARCH SDK_NAME SWIFT_ACTIVE_COMPILATION_CONDITIONS
    SWIFT_OPTIMIZATION_LEVEL SWIFT_VERSION XCODE_VERSION_ACTUAL
""".split()
LOCK = Path("Cadence.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
PRODUCT = Path("derived/Build/Products/Debug/Cadence Debug.app/Contents")
LIBRARY = PRODUCT / "MacOS/Cadence Debug.debug.dylib"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def run(*args, cwd=None):
    return subprocess.check_output(args, text=True, cwd=cwd).strip()


def digest(path):
    require(path.is_file() and not path.is_symlink(), "Expected a regular file")
    result = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def inventory(folder, chosen=None):
    """Commit to each relative path, length and SHA-256, without exposing absolute paths."""
    require(folder.is_dir() and not folder.is_symlink(), "Missing or linked model directory")
    paths = folder.rglob("*") if chosen is None else (folder / name for name in chosen)
    entries = []
    for path in sorted(paths):
        require(not path.is_symlink(), "Linked model entry")
        if path.is_dir() and chosen is None:
            continue
        size = path.stat().st_size
        require(path.is_file() and size > 0, "Incomplete model entry")
        entries.append([path.relative_to(folder).as_posix(), size, digest(path)])
    require(entries, "Empty asset set")
    encoded = json.dumps(entries, ensure_ascii=True, separators=(",", ":")).encode("ascii")
    return {"files": len(entries), "bytes": sum(row[1] for row in entries),
            "inventory_sha256": hashlib.sha256(encoded).hexdigest()}


def speech_assets(models):
    return {"openai_whisper-base.en": inventory(models / MODEL),
            "openai/whisper-base.en": inventory(models / TOKENIZER, TOKENIZER_FILES)}


def routes():
    report = json.loads(run("/usr/sbin/system_profiler", "SPAudioDataType", "-json"))
    devices = [item for group in report["SPAudioDataType"] for item in group.get("_items", [])]
    selected = {}
    for side in ("input", "output"):
        matches = [d for d in devices if d.get("coreaudio_default_audio_" + side + "_device") == "spaudio_yes"]
        require(len(matches) == 1 and matches[0].get("coreaudio_device_transport") ==
                "coreaudio_device_type_builtin", "Select one built-in default per direction")
        channels = int(matches[0]["coreaudio_device_" + side])
        rate = int(matches[0]["coreaudio_device_srate"])
        require(channels > 0 and rate > 0, "Invalid audio route")
        selected[side] = {"transport": "built-in", "channels": channels, "rate_hz": rate}
    return selected


def environment():
    def sysctl(key):
        return run("/usr/sbin/sysctl", "-n", key)

    return {
        "machine": sysctl("hw.model"), "chip": sysctl("machdep.cpu.brand_string"),
        "physical_cores": int(sysctl("hw.physicalcpu")), "memory_bytes": int(sysctl("hw.memsize")),
        "macOS": run("/usr/bin/sw_vers", "-productVersion"),
        "os_build": run("/usr/bin/sw_vers", "-buildVersion"),
        "xcode": run("/usr/bin/xcodebuild", "-version").splitlines(),
        "swift": run("/usr/bin/xcrun", "swiftc", "--version").splitlines(),
        "default_audio": routes(),
    }


def revision(directory):
    require(not run("git", "status", "--porcelain", cwd=directory), "Uncommitted checkout")
    return run("git", "rev-parse", "HEAD", cwd=directory)


def inspect(root, commit):
    checkout = root / "Cadence"
    require(re.fullmatch(r"[a-f0-9]{40}", commit) and revision(checkout) == commit, "Wrong source pin")
    bundle = root / PRODUCT
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    require(info["CadenceSourceCommit"] == commit, "Wrong embedded build revision")
    settings = json.loads((root / "settings.json").read_text())
    require(len(settings) == 1 and settings[0]["target"] == "Cadence", "Unexpected target")
    options = {key: settings[0]["buildSettings"][key] for key in SETTINGS}
    expected = {"CONFIGURATION": "Debug", "ARCHS": "arm64", "ENABLE_TESTABILITY": "YES",
                "CODE_SIGNING_ALLOWED": "NO", "SWIFT_OPTIMIZATION_LEVEL": "-Onone"}
    require(all(options[k] == v for k, v in expected.items()), "Unexpected build mode")
    require(all(re.fullmatch(r"[- ._a-zA-Z0-9]+", v) for v in options.values()), "Unexpected setting value")
    for binary in (bundle / "MacOS/Cadence Debug", root / LIBRARY):
        require(run("/usr/bin/lipo", "-archs", binary) == options["ARCHS"], "Architecture mismatch")
    pins = json.loads((checkout / LOCK).read_bytes())["pins"]
    deps = {entry["identity"]: entry["state"] for entry in pins}
    installed = {folder.name.lower(): revision(folder) for folder in (root / "packages/checkouts").iterdir()
                 if folder.is_dir()}
    require(len(pins) == len(deps) and installed == {k: v["revision"] for k, v in deps.items()},
            "Package checkouts differ from the recorded lock")
    config = (checkout / "Cadence/Models/DictationModels.swift").read_text()
    engine = (checkout / "Cadence/Services/WhisperKitTranscriptionEngine.swift").read_text()
    require("var model: WhisperModelOption = .baseEnglish" in config and
            "var decodingMode: WhisperDecodingMode = .greedy" in config and
            'language: "en"' in engine and 'return "openai_whisper-base.en"' in engine,
            "Review changes to speech defaults before measuring")
    return ({"commit": commit, "app": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"],
             "debug_library_sha256": digest(root / LIBRARY), "executable_sha256": digest(bundle / "MacOS/Cadence Debug")},
            {"options": options, "lock_sha256": digest(checkout / LOCK), "packages": deps})


def freeze(root, candidate, models):
    require(candidate != BASE, "Choose a distinct candidate")
    start = environment()
    before, left = inspect(root / "reference-baseline", BASE)
    after, right = inspect(root / "reference-candidate", candidate)
    require(left == right, "Build settings or dependencies differ")
    assets = speech_assets(models)
    require(start == environment(), "Reference environment changed during inspection")
    return {"schema": 1, "purpose": "Local Debug comparison only", "environment": start,
            "baseline": before, "candidate": after, "shared_build": left,
            "speech": {"language": "en", "decoding": "greedy", "assets": assets}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("candidate")
    parser.add_argument("record", type=Path)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    models = Path.home() / "Library/Application Support/Cadence/WhisperKit/models"
    result = freeze(args.root, args.candidate, models)
    encoded = (json.dumps(result, indent=2, sort_keys=True) + "\n").encode("utf-8")
    if args.verify:
        require(args.record.read_bytes() == encoded, "Reference record drifted")
    else:
        with args.record.open("xb") as output:
            output.write(encoded)
    print("Reference SHA-256", hashlib.sha256(encoded).hexdigest())


if __name__ == "__main__":
    main()
