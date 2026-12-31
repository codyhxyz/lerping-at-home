#!/usr/bin/env python3
"""What the Mac release needs and Xcode Cloud cannot make: the captures, which
are not in git, and the stills, which need a GPU.

Packs build/release, where `make mac-pack` stages it, and pins every hash in
Packaging/release-resources.sha256. A capture is a file of its own, so a release
that changes no capture uploads none; the rest is tars, with the SimReady objects
and their textures in their own, and the same files always make the same ones. --remote uploads what the platform does not have yet.
--fetch is the other direction, for ci_scripts/ci_post_clone.sh, and stops if
git has moved on from what was packed. Xcode Cloud runs that with the Python 3.9
in Xcode.
"""

from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parent.parent
STAGE = ROOT / "build/release"
PINS = ROOT / "Packaging/release-resources.sha256"
SITE = "https://lerping.codyh.xyz/release"
RESOURCES = "Lerping@Home.saver/Contents/Resources"
# A file goes in the first of these its path belongs to. R2 takes 300 MiB at a time.
TARS = {"textures.tar": f"{RESOURCES}/SimReady/textures/", "simready.tar": f"{RESOURCES}/SimReady/", "resources.tar": ""}
# What the pack holds a copy of, and where git has the original.
IN_GIT = {f"{RESOURCES}/Shaders": "Sources/Shaders", f"{RESOURCES}/Critter": "Sources/Critter",
          f"{RESOURCES}/NOTICE.txt": "NOTICE.txt", f"{RESOURCES}/LICENSE": "LICENSE", "app/NOTICE.txt": "NOTICE.txt"}


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for part in iter(lambda: file.read(1 << 20), b""):
            digest.update(part)
    return digest.hexdigest()


def plain(entry):
    entry.mtime, entry.mode = 0, 0o644
    entry.uid = entry.gid = 0
    entry.uname = entry.gname = ""
    return entry


def url(digest, name):
    return f"{SITE}/{digest}{Path(name).suffix}"


def pack():
    files = sorted(path for path in STAGE.rglob("*") if path.is_file() and path.name not in {".DS_Store", *TARS})
    captures = [path for path in files if path.suffix == ".lsplat"]
    assert captures, "build/release holds no captures: run `make mac-pack`"
    left = [path.relative_to(STAGE).as_posix() for path in files if path not in captures]
    for name, prefix in TARS.items():
        inside = [path for path in left if path.startswith(prefix)]
        left = [path for path in left if not path.startswith(prefix)]
        with tarfile.open(STAGE / name, "w", format=tarfile.USTAR_FORMAT) as tar:
            for path in inside:
                tar.add(STAGE / path, path, filter=plain)
        assert (STAGE / name).stat().st_size < 300 << 20, f"{name} is over what R2 takes in one upload"
    pins = [(sha256(path), path.relative_to(STAGE).as_posix()) for path in [*(STAGE / name for name in TARS), *captures]]
    PINS.write_text("".join(f"{digest}  {name}\n" for digest, name in pins))
    size = sum((STAGE / name).stat().st_size for _, name in pins)
    print(f"OK    {len(pins)} files, {size / 1e6:.0f} MB")
    return pins


def upload(pin):
    digest, name = pin
    if subprocess.run(["curl", "-fsSI", "-o", "/dev/null", url(digest, name)], capture_output=True).returncode == 0:
        return f"      have {name}"
    subprocess.run(["wrangler", "r2", "object", "put", f"lerping-private-media/release/{digest}", "--file", STAGE / name,
                    "--content-type", "application/octet-stream", "--remote"], cwd=ROOT / "platform", check=True, capture_output=True)
    return f"      sent {name}"


def fetch(pin):
    digest, name = pin
    path = STAGE / name
    if not (path.exists() and sha256(path) == digest):
        path.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["curl", "-fsS", "--retry", "3", "-o", path, url(digest, name)], check=True)
        assert sha256(path) == digest, f"{name} is not the file that was packed"


def stale():
    for packed, original in IN_GIT.items():
        packed = STAGE / packed
        for path in sorted(packed.iterdir()) if packed.is_dir() else [packed]:
            source = ROOT / original / path.name if packed.is_dir() else ROOT / original
            if not source.exists() or source.read_bytes() != path.read_bytes():
                yield source.relative_to(ROOT).as_posix()


def main(mode):
    with ThreadPoolExecutor(4) as pool:
        if mode == "--fetch":
            list(pool.map(fetch, [line.split("  ", 1) for line in PINS.read_text().splitlines()]))
            for name in TARS:
                with tarfile.open(STAGE / name) as tar:
                    tar.extractall(STAGE)
                (STAGE / name).unlink()
            changed = list(stale())
            if changed:
                sys.exit(f"error: changed since the resources were packed: {', '.join(changed)}. Run: make mac-pack REMOTE=1")
            print("OK    resources match git")
            return
        pins = pack()
        if mode == "--remote":
            for line in pool.map(upload, pins):
                print(line, flush=True)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "")
