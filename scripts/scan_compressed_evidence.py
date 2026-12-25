"""Inspect compressed Xcode result members and activity logs without unpacking them to disk."""

import gzip
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import zlib


def files(root):
    # The shell rejects symlinks before the raw scan. Check again on traversal.
    mode = root.lstat().st_mode
    if stat.S_ISREG(mode):
        yield root
    elif stat.S_ISDIR(mode):
        for child in root.iterdir():
            yield from files(child)
    else:
        raise OSError("Unexpected evidence entry")


def contains(stream, pattern, overlap):
    tail = b""
    while True:
        part = stream.read(512 * 1024)
        if not part:
            return False
        data = tail + part
        if pattern.search(data):
            return True
        tail = data[-overlap:] if overlap else b""


def zstd_hits(paths, pattern, overlap):
    decoder = shutil.which("zstd")
    if not decoder:
        raise OSError("No Zstandard decoder")
    # A result can contain tens of thousands of tiny members. Batch the
    # decoder, then confirm hits individually to exclude cross-file matches.
    with subprocess.Popen([decoder, "-qdc", "--", *paths], stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        try:
            matched = contains(process.stdout, pattern, overlap)
        finally:
            process.stdout.close()
        if process.wait() and not matched:
            raise OSError("Incomplete Zstandard stream")
    if not matched or len(paths) == 1:
        return matched
    return any(zstd_hits([path], pattern, overlap) for path in paths)


def scan(roots, markers):
    if not roots or not markers or not all(markers):
        raise ValueError("Missing inputs")
    pattern = re.compile(b"|".join(re.escape(marker) for marker in markers))
    overlap = max(map(len, markers)) - 1
    group = []
    group_bytes = 0
    count = 0
    for root in roots:
        for file in files(root):
            with file.open("rb") as stream:
                header = stream.read(4)
            if header.startswith(b"\x1f\x8b"):
                with gzip.open(file, "rb") as stream:
                    if contains(stream, pattern, overlap):
                        return 1
                count += 1
            elif header == b"\x28\xb5\x2f\xfd":
                group.append(file)
                group_bytes += len(os.fsencode(file)) + 1
                count += 1
                if len(group) >= 192 or group_bytes >= 48 * 1024:
                    if zstd_hits(group, pattern, overlap):
                        return 1
                    group, group_bytes = [], 0
    if group and zstd_hits(group, pattern, overlap):
        return 1
    if count:
        print(f"Inspected {count} compressed evidence members.")
    return 0


if __name__ == "__main__":
    try:
        n = int(sys.argv[1])
        sys.exit(scan([Path(arg) for arg in sys.argv[2 + n:]],
                      [os.fsencode(arg) for arg in sys.argv[2:2 + n]]))
    except (IndexError, OSError, ValueError, EOFError, zlib.error, RecursionError):
        # Never forward artifact paths, decoder diagnostics or matching bytes.
        sys.exit(2)
