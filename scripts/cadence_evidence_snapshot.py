"""Build and verify a privacy-scanned, write-once release evidence snapshot."""

import hashlib
import json
import os
from pathlib import Path
import re
import stat
import tempfile
from datetime import datetime

WORKDAY_SUBSETS = {"slackTasks", "certifiedClaudeCodeTasks", "respondOrEditTasks", "atMostLightEditTasks"}
COUNT_FIELDS = {"actionsTotal", "actionsGeneral", "actionsMessaging", "actionsCoding", "workdays"} | WORKDAY_SUBSETS
INCIDENT_CODES = {"staleInsertion", "misdirectedInsertion", "environmentSwitch", "lostDraft", "privacyIncident"}
BLOCK = 1024 * 1024


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def stamp(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def digest_file(path, *, content=False):
    """Never follow links or wait on a pipe. Notice edits or replacement during a read."""
    path = Path(path)
    original = path.lstat()
    require(stat.S_ISREG(original.st_mode), "Evidence must be a regular file.")
    if content:
        require(original.st_size <= BLOCK, "Aggregate or manifest exceeds the size limit.")
    digest = hashlib.sha256()
    data = bytearray()
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(path, flags), "rb") as stream:
        require(stamp(os.fstat(stream.fileno())) == stamp(original), "File changed before reading.")
        for chunk in iter(lambda: stream.read(BLOCK), b""):
            digest.update(chunk)
            if content:
                data.extend(chunk)
        require(stamp(os.fstat(stream.fileno())) == stamp(original), "File changed during reading.")
    require(stamp(path.lstat()) == stamp(original), "File replaced during reading.")
    return digest.hexdigest(), data


def tree_digest(root):
    """Hash the sorted relative path, type, and a fixed-size digest for every entry."""
    digest = hashlib.sha256(b"Cadence evidence tree v1\0")

    def visit(folder):
        before = folder.lstat()
        require(stat.S_ISDIR(before.st_mode), "Linked or invalid evidence directory.")
        for entry in sorted(folder.iterdir()):
            info = entry.lstat()
            relative = entry.relative_to(root).as_posix().encode("utf-8")
            digest.update(len(relative).to_bytes(8, "big"))
            digest.update(relative)
            if stat.S_ISDIR(info.st_mode):
                digest.update(b"D")
                visit(entry)
            else:
                digest.update(b"F")
                digest.update(bytes.fromhex(digest_file(entry)[0]))
        require(stamp(folder.lstat()) == stamp(before), "Evidence directory changed during collection.")

    visit(root)
    return digest.hexdigest()


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "Duplicate JSON key in evidence.")
        result[key] = value
    return result


def read_json(data):
    try:
        value = json.loads(data, object_pairs_hook=unique_object)
    except (ValueError, UnicodeError):
        raise SystemExit("Invalid evidence JSON.") from None
    require(isinstance(value, dict), "Evidence must be a JSON object.")
    return value


def check_aggregates(data):
    item = read_json(data)
    require(bool(item) and item.keys() <= COUNT_FIELDS | {"incidentCodes"},
            "Dogfood artifact must contain aggregate keys only.")
    for key in item.keys() & COUNT_FIELDS:
        require(type(item[key]) is int and 0 <= item[key] <= 2**31 - 1,
                "Dogfood counts must be bounded nonnegative integers.")
    codes = item.get("incidentCodes", [])
    require(isinstance(codes, list) and len(codes) <= len(INCIDENT_CODES)
            and all(isinstance(code, str) and code in INCIDENT_CODES for code in codes)
            and len(set(codes)) == len(codes), "Use only distinct approved incident codes.")
    if {"actionsTotal", "actionsGeneral", "actionsMessaging", "actionsCoding"} <= item.keys():
        require(item["actionsTotal"] == sum(item[k] for k in ("actionsGeneral", "actionsMessaging", "actionsCoding")),
                "Dogfood action totals disagree.")
    if item.keys() & WORKDAY_SUBSETS:
        require(WORKDAY_SUBSETS | {"actionsTotal", "workdays", "incidentCodes"} <= item.keys(),
                "Extended counts require all four subsets, total tasks, workdays and explicit incident reporting.")
        total = item["actionsTotal"]
        require(all(item[field] <= total for field in WORKDAY_SUBSETS)
                and item["slackTasks"] + item["certifiedClaudeCodeTasks"] <= total,
                "Task subsets exceed the number of genuine tasks.")
        require(item["workdays"] <= total, "Each counted workday needs at least one task.")
    return item


def review_workdays(data):
    """Check the reported arithmetic only. A release owner must verify provenance and decide."""
    item = check_aggregates(data)
    misses = []
    if item.get("incidentCodes"):
        misses.append("criticalIncident")
    if not WORKDAY_SUBSETS <= item.keys():
        return {"coverage": "incomplete", "misses": misses, "releaseDecision": "NOT_RUN"}
    for field, limit in (("workdays", 5), ("actionsTotal", 40), ("slackTasks", 20),
                         ("certifiedClaudeCodeTasks", 20), ("respondOrEditTasks", 6)):
        if item[field] < limit:
            misses.append(field)
    total, light = item["actionsTotal"], item["atMostLightEditTasks"]
    if not total or 10 * light < 9 * total:
        misses.append("atMostLightEditTasks")
    return {"coverage": "reported", "misses": misses, "releaseDecision": "NOT_RUN",
            "atMostLightEditFraction": [light, total] if total else None}


def snapshot(specs, output):
    records, paths, labels = [], [], set()
    for spec in specs:
        label, separator, value = spec.partition("=")
        require(separator and value and re.fullmatch(r"[A-Za-z0-9_.-]+", label), "Invalid evidence label.")
        require(label.casefold() not in labels, "Duplicate evidence label.")
        labels.add(label.casefold())
        path = Path(value)
        require(".." not in path.parts and not path.is_symlink(), "Refusing a linked or escaping evidence path.")
        resolved = path.resolve(strict=True)
        require(resolved != output and resolved not in output.parents, "Keep output outside the evidence inputs.")
        folder = path.is_dir()
        if label.casefold() == "dogfood":
            require(not folder, "Dogfood must be an aggregate JSON file.")
            digest, data = digest_file(path, content=True)
            check_aggregates(data)
        elif folder:
            digest = tree_digest(path)
        else:
            digest = digest_file(path)[0]
        records.append({"label": label, "kind": "tree-v1" if folder else "file", "sha256": digest})
        paths.append(str(resolved))
    return sorted(records, key=lambda item: item["label"]), paths


def seal(path, manifest, specs, *, verify, scan, validate):
    """Publish only the exact scanned bytes, or compare a prior snapshot without changing it."""
    path = Path(path)
    require(not path.is_symlink(), "Refusing a linked manifest.")
    if not verify:
        require(not os.path.lexists(path), "Refusing to overwrite finalized manifest or earlier snapshot.")
    output = path.parent.resolve(strict=True) / path.name
    records, paths = snapshot(specs, output)
    manifest = dict(manifest, evidenceArtifacts=records)
    previous = None
    if verify:
        previous = bytes(digest_file(output, content=True)[1])
        observed = read_json(previous)
        try:
            timestamp = datetime.strptime(observed["generatedAtMinuteUTC"], "%Y-%m-%dT%H:%M:00Z")
        except (KeyError, TypeError, ValueError):
            raise SystemExit("Invalid manifest timestamp.") from None
        manifest["generatedAtMinuteUTC"] = timestamp.strftime("%Y-%m-%dT%H:%M:00Z")
    encoded = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8")
    require(len(encoded) <= BLOCK, "Manifest exceeds the size limit.")
    if verify:
        require(previous == encoded, "Manifest does not match the source, release or evidence.")
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".cadence-seal-") as work:
        staged = Path(work) / "manifest.json"
        with staged.open("xb") as stream:
            stream.write(encoded)
            stream.flush()
            os.fchmod(stream.fileno(), 0o444)
            os.fsync(stream.fileno())
        scan([str(staged)] + paths)
        require(snapshot(specs, output) == (records, paths), "Evidence changed while scanning.")
        validate()
        require(bytes(digest_file(staged, content=True)[1]) == encoded, "Scanned manifest changed.")
        if verify:
            require(bytes(digest_file(output, content=True)[1]) == encoded, "Manifest changed during verification.")
        else:
            # Atomic create-if-absent. A racing file, directory or symlink always wins.
            os.link(staged, output, follow_symlinks=False)
    return hashlib.sha256(encoded).hexdigest()


if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description="Check aggregate workday counts without making a release decision.")
    parser.add_argument("--review-workdays", required=True, type=Path)
    source = parser.parse_args().review_workdays
    review = review_workdays(digest_file(source, content=True)[1])
    print(json.dumps(review, sort_keys=True))
    if review["coverage"] != "reported" or review["misses"]:
        raise SystemExit(1)
