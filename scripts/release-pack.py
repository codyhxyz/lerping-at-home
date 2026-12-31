#!/usr/bin/env python3
"""What the Mac release needs and Xcode Cloud cannot make: the captures, which
are not in git, and the stills, which need a GPU.

Packs build/release, where `make mac-pack` stages it, and pins what the build
needs in Packaging/release-resources.sha256. What the app downloads when it is
asked to goes in Packaging/packs.json, which it carries: a capture is a file of
its own, so a release that changes no capture uploads none, and the rest is tars.
The same files always make the same ones. --remote uploads what the platform
does not have yet.
--fetch is the other direction, for ci_scripts/ci_post_clone.sh, and stops if
git has moved on from what was packed. Xcode Cloud runs that with the Python 3.9
in Xcode.
"""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parent.parent
STAGE = ROOT / "build/release"
PINS = ROOT / "Packaging/release-resources.sha256"
SITE = "https://lerping.codyh.xyz/release"
RESOURCES = "Lerping@Home.saver/Contents/Resources"
PACKS = STAGE / "packs"
CATALOG = ROOT / "Packaging/packs.json"
TAR = "resources.tar"
# By collection. A file goes in the first of these its path in the pack belongs to.
PACK_TARS = {"splats": {"paths.tar": ""}, "simready": {"textures.tar": "textures/", "objects.tar": ""}}
# What the pack holds a copy of, and where git has the original.
IN_GIT = {f"{RESOURCES}/Shaders": "Sources/Shaders", f"{RESOURCES}/Critter": "Sources/Critter",
          f"{RESOURCES}/NOTICE.txt": "NOTICE.txt", f"{RESOURCES}/packs.json": "Packaging/packs.json", f"{RESOURCES}/LICENSE": "LICENSE", "app/NOTICE.txt": "NOTICE.txt"}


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


def tar(path, root, files):
    with tarfile.open(path, "w", format=tarfile.USTAR_FORMAT) as archive:
        for file in files:
            archive.add(file, file.relative_to(root).as_posix(), filter=plain)
    assert path.stat().st_size < 300 << 20, f"{path.name} is over what R2 takes in one upload"


def inside(root):
    return sorted(path for path in root.rglob("*") if path.is_file() and not path.name.startswith("."))


def pack():
    """What to upload: a digest and a file for each."""
    catalog, uploads = {}, []

    def entry(path, **more):
        digest = sha256(path)
        uploads.append((digest, path))
        return {"name": path.name, "sha256": digest, "bytes": path.stat().st_size, **more}

    for slug, tars in PACK_TARS.items():
        root = PACKS / slug
        for name in tars:
            (root / name).unlink(missing_ok=True)
        left = inside(root)
        singles = [path for path in left if path.suffix == ".lsplat"]
        left = [path for path in left if path not in singles]
        entries = [entry(path) for path in singles]
        for name, prefix in tars.items():
            members = [path for path in left if path.relative_to(root).as_posix().startswith(prefix)]
            assert members, f"nothing for {name}: run `make mac-pack`"
            left = [path for path in left if path not in members]
            tar(root / name, root, members)
            entries.append(entry(root / name, unpacked=sum(path.stat().st_size for path in members)))
        catalog[slug] = {"files": entries}
        print(f"OK    {slug}: {len(entries)} files, {sum(item['bytes'] for item in entries) / 1e6:.0f} MB")
    CATALOG.write_text(json.dumps(catalog, indent=1) + "\n")
    (STAGE / RESOURCES / "packs.json").write_bytes(CATALOG.read_bytes())

    (STAGE / TAR).unlink(missing_ok=True)
    tar(STAGE / TAR, STAGE, [path for path in inside(STAGE) if PACKS not in path.parents])
    digest = sha256(STAGE / TAR)
    PINS.write_text(f"{digest}  {TAR}\n")
    print(f"OK    {TAR}, {(STAGE / TAR).stat().st_size / 1e6:.0f} MB")
    return [(digest, STAGE / TAR), *uploads]


def upload(pin):
    digest, path = pin
    if subprocess.run(["curl", "-fsSI", "-o", "/dev/null", url(digest, path.name)], capture_output=True).returncode == 0:
        return f"      have {path.name}"
    subprocess.run(["wrangler", "r2", "object", "put", f"lerping-private-media/release/{digest}", "--file", path,
                    "--content-type", "application/octet-stream", "--remote"], cwd=ROOT / "platform", check=True, capture_output=True)
    return f"      sent {path.name}"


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
            with tarfile.open(STAGE / TAR) as archive:
                archive.extractall(STAGE)
            (STAGE / TAR).unlink()
            changed = list(stale())
            if changed:
                sys.exit(f"error: changed since the resources were packed: {', '.join(changed)}. Run: make mac-pack REMOTE=1")
            print("OK    resources match git")
            return
        uploads = pack()
        if mode == "--remote":
            for line in pool.map(upload, uploads):
                print(line, flush=True)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "")
