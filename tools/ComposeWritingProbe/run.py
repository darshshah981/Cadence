"""Run the digest-pinned Compose study against one testable, arm64 Debug app."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CORPUS = "250c3919d6f0698f0ae670dbd2196f544aa186ac8f7e4e4d1294901a23bd0530"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def summarize(folder, cases):
    rows = {}
    for path in sorted(folder.glob("*.json")):
        if path.name == "index.json":
            continue
        row = json.loads(path.read_bytes())
        key = (row["id"], row["mode"])
        require(key not in rows and path.name == ".".join([*key, "json"]), "Duplicate or misplaced trace")
        require(row["provider"].endswith(".FoundationModelsScribeProvider"), "Unexpected provider")
        require(row["providerFallback"] is False and row["manualEdit"] is False, "Unexpected route")
        request = (row["system"] + "\0" + row["user"]).encode()
        if "prepared" in row:
            request += b"\0preparedDraft\0" + row["prepared"].encode()
            require(row["execution"] == "prepared" and row["model"] == "none", "Misclassified local draft")
        else:
            require(row["execution"] == "generation" and row["model"] == "SystemLanguageModel.default",
                    "Unknown generator")
        require(digest(request) == row["promptSHA256"], "Mismatched request")
        require(row["retry"] == (row["mode"] == "correction-retry"), "Mismatched retry")
        require(row["outcome"] in {"reviewed", "rejected", "unchanged", "provider-error"}, "Unknown outcome")
        require(("final" in row) == (row["outcome"] == "reviewed"), "Review evidence missing")
        if "final" in row:
            require(row["reviewChanged"] == (row["final"] != row["raw"]), "Incorrect review delta")
        rows[key] = row
    expected = set()
    for item in cases:
        name = item["id"]
        mode = "missing-source-challenge" if name == "list-empty" else "primary"
        expected.add((name, mode))
        first = rows[name, mode]
        require(first["sequence"] == 1, "Missing first attempt")
        if item.get("retry"):
            expected.add((name, "correction-retry"))
            retry = rows[name, "correction-retry"]
            require(retry["sequence"] == 2 and retry["promptSHA256"] != first["promptSHA256"],
                    "No independent correction prompt")
        elif "prepared" in first:
            expected.add((name, "challenge"))
            second = rows[name, "challenge"]
            require(second["sequence"] == 2 and "prepared" not in second and
                    (first["system"], first["user"]) == (second["system"], second["user"]),
                    "Forced generation changed the prompt")
    require(expected == set(rows), "Unexpected or missing attempts")
    return [{k: v for k, v in row.items() if k not in {"system", "user", "prepared", "raw", "final"}}
            | {key + "SHA256": digest(row[key].encode()) for key in ("raw", "final") if key in row}
            for row in rows.values()]


def build_probe(derived, folder):
    product = derived / "Build/Products/Debug"
    lib = product / "Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib"
    tool = folder / "trace"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-I", product,
                    "-F", product / "PackageFrameworks", "-Xcc",
                    "-fmodule-map-file=" + str(derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"),
                    "-Xlinker", "-rpath", "-Xlinker", lib.parent, "-Xlinker", "-rpath", "-Xlinker",
                    product / "PackageFrameworks", HERE / "Probe.swift", lib, "-o", tool], check=True)
    env = {"HOME": str(folder), "CFFIXED_USER_HOME": str(folder), "TMPDIR": str(folder) + "/",
           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
    return tool, lib, env


def run(derived, parent):
    os.umask(0o077)
    require(parent.is_dir() and Path("/private/tmp") in parent.parents, "Use a private temporary parent")
    corpus = (HERE / "cases.json").read_bytes()
    require(digest(corpus) == CORPUS, "Unrecognized synthetic corpus")
    folder = Path(tempfile.mkdtemp(dir=parent, prefix="compose-study."))
    print("Private run", folder.name, flush=True)
    tool, lib, env = build_probe(derived, folder)
    before = digest(lib.read_bytes())
    subprocess.run([tool, lib], cwd=folder, env=env, input=corpus, check=True, timeout=1200)
    require(before == digest(lib.read_bytes()), "The app changed mid-study")
    rows = summarize(folder, json.loads(corpus))
    with (folder / "index.json").open("x") as file:
        json.dump({"corpusSHA256": CORPUS, "librarySHA256": before, "os": platform.mac_ver()[0],
                   "driverSHA256": digest((HERE / "Probe.swift").read_bytes()), "attempts": rows},
                  file, indent=2, sort_keys=True)
    print("Matched", len(rows), "attempts. Human grading is separate.")
    require(not any(row["outcome"] == "provider-error" for row in rows), "Incomplete generation")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived", type=Path)
    parser.add_argument("scratch", type=Path)
    args = parser.parse_args()
    run(args.derived.resolve(), args.scratch.resolve())
