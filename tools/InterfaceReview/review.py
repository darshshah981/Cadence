"""Capture Cadence's own isolated review views. No screen capture or visible windows."""
import argparse
import hashlib
import html
import json
import os
import plistlib
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory
import uuid

SOURCE = Path(__file__).resolve().with_name("Review.swift")
RULES = """(version 1)(allow default)(deny network-outbound (remote ip "*:*"))
(deny file-write* (subpath (param "REALHOME")))
(deny file-read* (subpath (string-append (param "REALHOME") "/Library/Application Support/Cadence"))
(subpath (string-append (param "REALHOME") "/Documents"))
(subpath (string-append (param "REALHOME") "/Desktop")))"""


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def checked_frames(directory):
    manifest = directory / "manifest.json"
    require(manifest.is_file() and not manifest.is_symlink(), "Missing manifest")
    data = json.loads(manifest.read_bytes())
    require(len({r["name"] for r in data}) == len(data) > 0, "Empty or duplicate frames")
    require(set(p.name for p in directory.iterdir()) == {r["name"] for r in data} | {"manifest.json"},
            "Unexpected files")
    for r in data:
        name = r["name"]
        require(re.fullmatch(r"(light|dark|large)-[a-z0-9-]+\.png", name), "Invalid file name")
        file = directory / name
        require(not file.is_symlink() and digest(file) == r["sha256"], "Changed pixels")
    # Different reading sizes can require a different number of pages. Bind
    # each column to its own top frame and require every intermediate offset.
    tops = {row["name"][:-8]: row for row in data if row["name"].endswith("-top.png")}
    required = {}
    for key, row in tops.items():
        steps = row["scrollSteps"]
        require(type(steps) is int and 0 <= steps <= 64, "Invalid scroll count")
        extent = row["scrollExtent"]
        require(type(extent) is int and extent >= 0 and (extent > 1) == (steps > 0), "Invalid scroll extent")
        for step in range(steps + 1):
            suffix = "top" if step == 0 else ("bottom" if step == steps else f"middle-{step}")
            required[f"{key}-{suffix}.png"] = (steps, extent, step * extent / max(1, steps))
    require({r["name"] for r in data} == set(required), "Missing or extra scroll frame")
    for row in data:
        steps, extent, target = required[row["name"]]
        offset = row["scrollOffset"]
        require(type(offset) is int and type(row["scrollSteps"]) is int and type(row["scrollExtent"]) is int
                and (row["scrollSteps"], row["scrollExtent"]) == (steps, extent)
                and (target == 0 or offset > 0) and abs(offset - target) <= 2, "Incomplete scroll")
    return data


def check_accessibility(data, *, workspace=False):
    overlays = {prefix + state + "-356" for prefix in ("notch", "notch-floating") for state in
                ("", "-versions", "-size", "-edit", "-copy-only", "-partial", "-save", "-replace",
                 "-forget", "-forget-all", "-paused", "-retry")}
    views = overlays | {"bar-209", "meeting-empty-759", "meeting-sidebar-empty-220", "meeting-sidebar-260",
                        "meeting-sidebar-recovery-220", "meeting-sidebar-message-220", "history-980", "history-detail-980"}
    if workspace:
        views = {"home-ready-980", "home-ready-1228", "home-model-980", "home-permissions-980",
                 "guide-ready-680", "guide-model-680", "guide-permissions-680"}
    expected = {f"{appearance}-{view}-top.png" for appearance in ("light", "dark", "large") for view in views}
    checked = set()
    for row in data:
        if "accessibilityElementsChecked" in row:
            count = row["accessibilityElementsChecked"]
            require(type(count) is int and 1 < count < 2000, "Invalid local hierarchy")
            checked.add(row["name"])
    require(checked == expected, "Incomplete local accessibility coverage")
    return len(checked)


def gallery(data, output):
    variants = ["light", "dark", "large"]
    groups = {}
    for phase, frames in data.items():
        for frame in frames:
            appearance, suffix = frame["name"][:-4].split("-", 1)
            groups.setdefault((phase, suffix), {})[appearance] = frame
    body = []
    for (phase, suffix), panes in groups.items():
        if suffix.endswith("-top"):
            require(set(panes) == set(variants), "Missing appearance")
        title = suffix.replace("-", " ").capitalize()
        cards = []
        for variant in variants:
            label = {"light": "Light", "dark": "Dark", "large": "Larger text request · high contrast"}[variant]
            if variant not in panes:
                cards.append(f'<figure><figcaption>{label}</figcaption>Content ends earlier.</figure>')
                continue
            row = panes[variant]
            url = f'{phase}/{row["name"]}'
            cards.append(f'<figure><figcaption>{label}</figcaption><a href="{url}">'
                         f'<img width="{row["width"]}" height="{row["height"]}" loading="lazy" '
                         f'src="{url}" alt="{html.escape(title)} in {label}"></a></figure>')
        body.append(f'<section><h2>{html.escape(title)}</h2><div>{"".join(cards)}</div></section>')
    page = """<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file:; style-src 'unsafe-inline'">
<title>Cadence · Interface review</title>
<style>
*{box-sizing:border-box}body{font:15px/1.4 -apple-system,system-ui;margin:0;background:#f5f4f0;color:#252322}
main{max-width:1650px;padding:24px 4vw;margin:auto}header{max-width:780px}h1{font-size:32px;letter-spacing:-1px}
section{border-top:1px solid #cdcac2;margin:32px 0}h2{font-size:18px;font-weight:600}
section>div{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:16px;align-items:start}
figure{margin:0}figcaption{margin-bottom:7px;font-size:13px;color:#534e47}
img{display:block;max-width:100%;height:auto;box-shadow:0 1px 6px #0002;border-radius:6px}
a:focus-visible{outline:3px solid #007a72}a{display:block;background:#dfddd7}
@media(max-width:760px){section>div{grid-template-columns:1fr}}
</style><main><header><h1>Cadence interface review</h1>
<p>Private, synthetic views rendered without opening windows. Choose a frame for the full image.
The menu shows its content without the system menu chrome. The meeting sidebar and detail render separately.
Fixed-size fonts can look identical across variants. No keyboard, spoken feedback or physical display result
can be inferred from a still frame.</p></header>"""
    (output / "index.html").write_text(page + "\n".join(body) + "</main></html>\n")


def run(derived, output):
    os.umask(0o077)
    output.mkdir(mode=0o700, exist_ok=False)
    product = derived / "Build/Products/Debug"
    contents = product / "Cadence Debug.app/Contents"
    app = contents / "MacOS"
    library = app / "Cadence Debug.debug.dylib"
    module = derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
    resources = contents / 'Resources'
    sources = [library, SOURCE, Path(__file__), resources / 'Assets.car', resources / 'AppIcon.icns']
    before = {p.name: digest(p) for p in sources}
    data = {}
    with TemporaryDirectory(prefix="cadence-ui-build-", dir="/private/tmp") as build:
        bundle = Path(build) / "Review.app/Contents"
        (bundle / "MacOS").mkdir(parents=True)
        (bundle / "Resources").mkdir()
        tool = bundle / "MacOS/review"
        # SwiftUI's Image(named:) looks up the compiled asset catalog in Bundle.main.
        # Use a distinct, inert bundle identity and only copy the two required assets.
        (bundle / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": "review", "CFBundlePackageType": "APPL",
            "CFBundleIdentifier": "local.cadence.offscreen." + uuid.uuid4().hex,
            "LSBackgroundOnly": True
        }))
        for filename in ("Assets.car", "AppIcon.icns"):
            shutil.copyfile(resources / filename, bundle / "Resources" / filename)
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                        "-I", product, "-F", product / "PackageFrameworks", "-Xcc", "-fmodule-map-file=" + str(module),
                        "-Xlinker", "-rpath", "-Xlinker", app, "-Xlinker", "-rpath", "-Xlinker",
                        product / "PackageFrameworks", SOURCE, library, "-o", tool], check=True)
        for phase in ("workspace", "full", "disabled"):
            with TemporaryDirectory(prefix="cadence-interface-", dir="/private/tmp") as folder:
                root = Path(folder)
                for d in ["tmp", "home", "frames"]:
                    (root / d).mkdir()
                env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(root / "home"),
                       "CFFIXED_USER_HOME": str(root / "home"), "TMPDIR": str(root / "tmp") + "/",
                       "CADENCE_REVIEW_MODE": phase, "CADENCE_GRANOLA_ENABLED": "1" if phase == "full" else "0"}
                command = ["/usr/bin/sandbox-exec", "-D", "REALHOME=" + str(Path.home()), "-p", RULES,
                           tool, "--scribe-fixture", "settings", "--recording-journey", str(uuid.uuid4()).upper(),
                           "--meeting-review", "--offscreen-review"]
                if phase == "disabled":
                    command.append("--disable-scribe")
                subprocess.run(command, env=env, cwd=root, check=True, timeout=240)
                require(not (root / "frames").is_symlink(), "Unexpected frame directory")
                data[phase] = checked_frames(root / "frames")
                shutil.copytree(root / "frames", output / phase)
                require(checked_frames(output / phase) == data[phase], "Copy changed")
    require(before == {p.name: digest(p) for p in sources}, "Inputs changed")
    gallery(data, output)
    accessibility_checks = check_accessibility(data["full"]) + check_accessibility(data["workspace"], workspace=True)
    result = {"inputs": before, "accessibilityChecks": accessibility_checks, "groups": {key: {
        "count": len(rows), "manifest": digest(output / key / "manifest.json"),
        "bottoms": sum(r["name"].endswith("-bottom.png") for r in rows),
        "views": sum(r["name"].endswith("-top.png") for r in rows)}
        for key, rows in data.items()}}
    (output / "receipt.json").write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
    print(result["groups"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("derived", type=lambda p: Path(p).resolve(strict=True))
    parser.add_argument("output", type=lambda p: Path(p).absolute())
    args = parser.parse_args()
    run(args.derived, args.output)
