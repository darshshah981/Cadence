"""Exercise cached dictation through the real cold load and optimization on Apple silicon."""
import argparse
import hashlib
import os
from pathlib import Path
import platform
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/ComposeTextEditSurfaceProbe"))
from workflow import synthesize  # noqa: E402

FIXTURE = "Please move the design review to Thursday afternoon and send the updated notes."
MODELS = {"base": ("base.en", "base.en"), "large": ("large-v3-v20240930_626MB", "large-v3")}
RULES = """(version 1)(allow default)(deny network-outbound (remote ip "*:*"))
(deny file-write* (subpath (param "REALHOME")))
(deny file-read* (subpath (string-append (param "REALHOME") "/Library/Application Support/Cadence")))"""


def run(derived, model):
    if platform.machine() != "arm64":
        raise SystemExit("The background acceleration check needs Apple silicon.")
    name, tokenizer = MODELS[model]
    models = Path.home() / "Library/Application Support/Cadence/WhisperKit/models"
    assets = ["argmaxinc/whisperkit-coreml/openai_whisper-" + name,
              "openai/whisper-" + tokenizer]
    products = derived / "Build/Products/Debug"
    binary = products / "Cadence Debug.app/Contents/MacOS"
    module = derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
    os.umask(0o077)
    with TemporaryDirectory(prefix="cadence-first-use-", dir="/private/tmp") as work:
        folder = Path(work)
        for subdir in ("home", "tmp"):
            (folder / subdir).mkdir()
        for asset in assets:
            source, destination = models / asset, folder / "cache/models" / asset
            if (not source.is_dir() or source.resolve() != source or
                    any(child.is_symlink() for child in source.rglob("*"))):
                raise SystemExit("Expected an installed, unlinked local model and tokenizer.")
            destination.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(["/bin/cp", "-cR", source, destination], check=True)
        synthesize(folder, "ordinary", FIXTURE)
        print("fixture_sha256=" + hashlib.sha256((folder / "ordinary.pcm").read_bytes()).hexdigest(),
              flush=True)
        executable = folder / "probe"
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                        "-I", products, "-F", products / "PackageFrameworks",
                        "-Xcc", "-fmodule-map-file=" + str(module),
                        "-Xlinker", "-rpath", "-Xlinker", binary,
                        "-Xlinker", "-rpath", "-Xlinker", products / "PackageFrameworks",
                        Path(__file__).with_name("FirstUse.swift"), binary / "Cadence Debug.debug.dylib",
                        "-o", executable], check=True)
        env = dict(HOME=str(folder / "home"), CFFIXED_USER_HOME=str(folder / "home"),
                   PATH="/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR=str(folder / "tmp") + "/")
        subprocess.run(["/usr/bin/sandbox-exec", "-D", "REALHOME=" + str(Path.home()),
                        "-p", RULES, executable, model], cwd=folder,
                       env=env, stdin=subprocess.DEVNULL, check=True, timeout=600)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived", type=Path, help="current unsigned Debug DerivedData")
    parser.add_argument("--model", choices=MODELS, default="base")
    args = parser.parse_args()
    run(args.derived.resolve(strict=True), args.model)
