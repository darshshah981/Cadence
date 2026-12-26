"""Opt-in, local-only inspection of a unique synthetic helper's macOS report."""
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import re
import resource
import subprocess
import time
from urllib.parse import unquote_to_bytes


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def preflight():
    # Never change the user's settings or upload a diagnostic.
    require(resource.getrlimit(resource.RLIMIT_CORE)[0] == 0, "Core dumps must be disabled")
    path = Path("/Library/Application Support/CrashReporter/DiagnosticMessagesHistory.plist")
    settings = plistlib.loads(path.read_bytes())
    require(settings.get("AutoSubmit") is False and settings.get("ThirdPartyDataSubmit") is False,
            "Automatic diagnostic sharing is enabled or unknown")
    root = Path.home() / "Library/Logs/DiagnosticReports"
    require(root.is_dir() and not root.is_symlink(), "Local diagnostic reports folder unavailable")
    return root


def image_uuid(path):
    data = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", path], text=True, timeout=10)
    matches = re.findall(r"^UUID: ([\da-fA-F-]{36}) \(arm64\) ", data, re.M)
    require(len(matches) == 1, "Missing unique arm64 image identity")
    return matches[0].lower()


def scan(data, secrets):
    decoded = unquote_to_bytes(data)
    for value in secrets:
        for encoding in ("utf-8", "utf-16le", "utf-16be"):
            marker = value.encode(encoding)
            encoded = base64.b64encode(marker).rstrip(b"=")
            require(all(part not in blob for blob in (data, decoded) for part in (marker, encoded)),
                    "A protected marker appeared in diagnostic evidence")


def inspect(data, *, name, pid, executable_uuid, library_uuid, markers):
    scan(data, markers)
    # macOS stores a one-line JSON header followed by a separate JSON object.
    first, separator, remainder = data.partition(b"\n")
    require(separator and remainder, "Incomplete report")
    header = json.loads(first)
    body = json.loads(remainder)
    require(isinstance(header, dict) and isinstance(body, dict), "Missing diagnostic objects")
    require(header.get("bug_type") == "309" and body.get("procName") == name
            and type(body.get("pid")) is int and body["pid"] == pid
            and body.get("exception", {}).get("signal") == "SIGABRT", "Unrelated process or signal")
    images = body.get("usedImages")
    require(isinstance(images, list) and images, "Missing loaded image list")
    for title, identifier in [(name, executable_uuid), ("Cadence Debug.debug.dylib", library_uuid)]:
        matches = [image for image in images if image.get("name") == title
                   and image.get("uuid", "").lower() == identifier]
        require(len(matches) == 1, "Missing or ambiguous loaded image identity")
    # Also inspect JSON-unescaped strings, including nested keys and values.
    scan(json.dumps([header, body], ensure_ascii=False).encode(), markers)
    return {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
            "loadedImages": len(images), "processAndSignalMatched": True, "bothImagesMatched": True}


def collect(root, **arguments):
    # Never enumerate, open or copy diagnostics for unrelated applications.
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        candidates = list(root.glob(arguments["name"] + "-*.ips"))
        require(len(candidates) <= 1, "Ambiguous diagnostic report")
        if candidates:
            report = candidates[0]
            require(report.is_file() and not report.is_symlink()
                    and report.stat().st_size <= 32 * 1024 * 1024, "Unexpected diagnostic file")
            try:
                return inspect(report.read_bytes(), **arguments)
            except json.JSONDecodeError:
                pass  # The writer can still be appending the trailing JSON object.
        time.sleep(0.5)
    raise RuntimeError("No complete attributable local diagnostic observed")
