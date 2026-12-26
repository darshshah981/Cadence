"""Exercise Cadence storage failures on a private, size-limited macOS disk image."""
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid


def require(value, message):
    if not value:
        raise RuntimeError(message)


def compile_client(derived, build, root, *, source="Faults.swift"):
    products = derived / "Build/Products/Debug"
    app = products / "Cadence Debug.app"
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == "com.darshshah.Cadence.debug" and
            len(build) == 40 and all(c in "0123456789abcdef" for c in build) and
            info["CadenceSourceCommit"] == build, "Use the specified revision's testable Debug build")
    binary = app / "Contents/MacOS/Cadence Debug.debug.dylib"
    require(binary.is_file() and not binary.is_symlink(), "Missing product library")
    module = derived / "Build/Intermediates.noindex/GeneratedModuleMaps/yyjson.modulemap"
    executable = root / "storage-faults"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors",
                    "-swift-version", "5", "-I", str(products), "-F", str(products / "PackageFrameworks"),
                    "-Xcc", "-fmodule-map-file=" + str(module), "-Xlinker", "-rpath",
                    "-Xlinker", str(binary.parent), "-Xlinker", "-rpath", "-Xlinker",
                    str(products / "PackageFrameworks"), str(Path(__file__).with_name(source).resolve()),
                    str(binary), "-o", str(executable)], timeout=90, check=True)
    print("Debug source", build, "library SHA-256", hashlib.sha256(binary.read_bytes()).hexdigest(), flush=True)
    return executable, binary


def run_case(root, volume, client, binary):
    capacity = shutil.disk_usage(volume)
    device = volume.stat().st_dev
    require(os.path.ismount(volume) and device != root.stat().st_dev and
            8 * 2**20 <= capacity.total <= 64 * 2**20, "Expected a dedicated, bounded test volume")
    nonce = str(uuid.uuid4()).upper()
    case = volume / ("case-" + nonce)
    case.mkdir(mode=0o700)
    (case / ".fixture").write_text(nonce, encoding="ascii")

    def phase(name, expected=0):
        require(case.stat().st_dev == device and not case.is_symlink(), "Lost test volume")
        result = subprocess.run([str(client), name, nonce, str(binary)], cwd=case,
                                env=dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root)),
                                timeout=30)
        require(result.returncode == expected, "Unexpected result during " + name)
        if expected:
            print("Disposable writer exited at pre-promotion boundary", expected, flush=True)

    phase("stage", 77)
    phase("recover")
    before = {item.name: hashlib.sha256(item.read_bytes()).digest() for item in (case / "notes").glob("*.json")}
    require(len(before) == 2, "Unexpected initial store")
    # The writer is capped independently of free space, even if the mount changes.
    filler = case / "padding"
    block = bytes(256 * 1024)
    with filler.open("xb", buffering=0) as out:
        require(os.fstat(out.fileno()).st_dev == device, "Padding must stay on the disposable volume")
        for _ in range(256):
            if shutil.disk_usage(case).free <= 768 * 1024:
                break
            require(out.write(block) == len(block), "Short padding write")
        os.fsync(out.fileno())
    remaining = shutil.disk_usage(case).free
    require(remaining <= 768 * 1024, "Volume was never under pressure")
    print("Image capacity", capacity.total, "bytes, free at challenge", remaining, flush=True)
    phase("pressure")
    after = {item.name: hashlib.sha256(item.read_bytes()).digest() for item in (case / "notes").glob("*.json")}
    require(before == after, "An unsuccessful write changed committed data")
    filler.unlink()
    phase("retry")
    phase("damaged")


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: faults.py <Debug DerivedData> <40-character source commit>")
    root = Path(tempfile.mkdtemp(prefix="cadence-storage-check-")).resolve()
    volume = root / "volume"
    volume.mkdir()
    image = root / "disposable.dmg"
    try:
        client, library = compile_client(Path(sys.argv[1]).resolve(), sys.argv[2], root)
        subprocess.run(["hdiutil", "create", "-size", "64m", "-fs", "HFS+", "-layout", "NONE", "-nospotlight",
                        "-volname", "CadenceStorageCheck", str(image)], timeout=60, check=True, stdout=subprocess.DEVNULL)
        subprocess.run(["hdiutil", "attach", str(image), "-mountpoint", str(volume),
                        "-nobrowse", "-noautoopen", "-owners", "on", "-quiet"], timeout=60, check=True)
        run_case(root, volume, client, library)
    finally:
        if os.path.ismount(volume):
            subprocess.run(["hdiutil", "detach", str(volume), "-quiet"], timeout=45, check=True)
            print("Private volume detached", flush=True)
        require(not os.path.ismount(volume) and not any(volume.iterdir()), "Verify mount before cleanup")
        shutil.rmtree(root)
        print("Temporary workspace removed", flush=True)


if __name__ == "__main__":
    main()
