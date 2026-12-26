"""Check real request serialization and local retention without sending traffic."""

import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
import time
from urllib.parse import unquote_to_bytes

ROOT = Path(__file__).resolve().parents[2]
SANDBOX = """
(version 1)
(allow default)
(deny network-outbound (remote ip "*:*"))
(deny file-write* (subpath (param "REALHOME")))
(deny file-read* (subpath (string-append (param "REALHOME") "/Library/Application Support/Cadence")))
"""


def check(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def run(derived, dest, *, crash=False):
    os.umask(0o077)
    check(Path("/private/tmp") in dest.parents and dest.is_dir(), "Use a private temporary parent")
    directory = Path(tempfile.mkdtemp(prefix="privacy-boundary.", dir=dest))
    print("Private run", directory.name, flush=True)
    home, temp = directory / "home", directory / "tmp"
    home.mkdir()
    temp.mkdir()
    product = derived / "Build/Products/Debug"
    binary = product / "Cadence Debug.app/Contents/MacOS/Cadence Debug.debug.dylib"
    proto = directory / (("CadP" if crash else "CadencePrivacy") + directory.name.split(".")[-1])
    flags = ["-D", "CADENCE_PRIVACY_CRASH_PROBE"] if crash else []
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", *flags,
        "-I", product, "-F", product / "PackageFrameworks",
        "-Xcc", "-fmodule-map-file=" + str(derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"),
        "-Xlinker", "-rpath", "-Xlinker", binary.parent,
        "-Xlinker", "-rpath", "-Xlinker", product / "PackageFrameworks",
        ROOT / "tools/PrivacyBoundaryProbe/Probe.swift", binary, "-o", proto,
    ], check=True)
    source = (ROOT / "CadenceTests/ScribePrivacyTests.swift").read_text()
    marker_list = source.split("static let privacyCanaries = [", 1)[1].split("]", 1)[0]
    markers = re.findall(r'^\s*"([^"]+)"', marker_list, re.M)
    check(len(set(markers)) == len(markers) == 12, "Expected the full marker set")
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(temp) + "/",
           "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
    if crash:
        import crash_report
        report_root = crash_report.preflight()
        check(not list(report_root.glob(proto.name + "-*.ips")), "Unexpected older report")
        executable_id = crash_report.image_uuid(proto)
        library_id = crash_report.image_uuid(binary)
        env["CADENCE_SYNTHETIC_CRASH"] = "1"
    command = ["/usr/bin/sandbox-exec", "-D", "REALHOME=" + str(Path.home()), "-p", SANDBOX, proto, binary]
    logs, console = directory / "process.log", directory / "console.log"
    with logs.open("xb") as output:
        stream = subprocess.Popen(["/usr/bin/log", "stream", "--style", "ndjson", "--level", "debug",
                                   "--predicate", 'process == "' + proto.name + '"'],
                                  stdout=output, stderr=subprocess.STDOUT)
        try:
            time.sleep(.7)
            check(stream.poll() is None, "Process-scoped log stream unavailable")
            with subprocess.Popen(command, cwd=directory, env=env, stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as child:
                try:
                    output_bytes, _ = child.communicate(input=json.dumps(markers).encode(), timeout=30)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.communicate()
                    raise
                child_pid, status = child.pid, child.returncode
            console.write_bytes(output_bytes)
            time.sleep(.6)
        finally:
            if stream.poll() is None:
                stream.send_signal(signal.SIGINT)
                try:
                    stream.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    stream.terminate()
                    stream.wait(timeout=3)
    # Never print raw logs, identifiers, request bodies or response text.
    safe = [line for line in output_bytes.decode(errors="replace").splitlines()
            if re.fullmatch(r"(?:boundary_(?:refused|failed) [A-Za-z0-9.-]+|(?:analytics_intercepted|provider_intercepted|diagnostics)=[A-Za-z0-9_= ]+)", line)]
    for line in safe:
        print(line, flush=True)
    check(status == (-signal.SIGABRT if crash else 0), "Probe did not reach its requested exit")
    check(len(safe) == 3 and safe[0].startswith("analytics_intercepted=3") and
          safe[1].startswith("provider_intercepted=1") and safe[2].startswith("diagnostics=true"),
          "Missing an explicit boundary result")
    if crash:
        summary = crash_report.collect(report_root, name=proto.name, pid=child_pid,
                                       executable_uuid=executable_id, library_uuid=library_id,
                                       markers=[*markers, "cadence-macos-", "phc_"])
        print("Matched local crash report", json.dumps(summary, sort_keys=True), flush=True)
    # Remove the tool itself before scanning. No marker is passed in argv or env.
    proto.unlink()
    subprocess.run(["bash", ROOT / "scripts/verify_scribe_privacy_canaries.sh", directory], check=True)
    files = [path for path in directory.rglob("*") if path.is_file()]
    for file in files:
        check(not file.is_symlink(), "Unexpected link in outputs")
        data = file.read_bytes()
        # The OS may log a public preference key while looking it up. The
        # identifier value, project key and content must never follow it.
        decoded = unquote_to_bytes(data)
        for marker in [*markers, "cadence-macos-", "phc_"]:
            for enc in ("utf-8", "utf-16le", "utf-16be"):
                token = marker.encode(enc)
                check(token not in data and token not in decoded, "A protected value was retained")
    events = [json.loads(line) for line in logs.read_bytes().splitlines() if line.startswith(b'{"')]
    names = [event.get("eventMessage") for event in events if event.get("category") == "Analytics"]
    check("analytics event=dictation_completed" in names, "No positive analytics log control")
    print("Scanned private files", len(files), "process log entries", len(events), "analytics controls", len(names))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived", type=Path)
    parser.add_argument("scratch", type=Path)
    parser.add_argument("--crash-report", action="store_true",
                        help="Abort only the isolated helper and inspect its local macOS report")
    args = parser.parse_args()
    run(args.derived.resolve(), args.scratch.resolve(), crash=args.crash_report)
