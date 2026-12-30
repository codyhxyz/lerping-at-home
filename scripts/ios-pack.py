#!/usr/bin/env python3
"""Pack what `make ios` collected for Xcode Cloud, which has neither the
captures nor a GPU to bake the cards' pictures with.

Writes build/ios/<sha256>.tar and pins that hash in ios/resources.sha256. The
same files always make the same archive. With --remote, puts it where
ios/ci_scripts/ci_post_clone.sh fetches it.
"""

import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "build/ios/Resources"
FOLDERS = ("Shaders", "Splats", "Images", "Thumbnails")


def plain(entry):
    entry.mtime, entry.mode = 0, 0o644
    entry.uid = entry.gid = 0
    entry.uname = entry.gname = ""
    return entry


def main(remote):
    packed = ROOT / "build/ios/resources.tar"
    with tarfile.open(packed, "w", format=tarfile.USTAR_FORMAT) as tar:
        for folder in FOLDERS:
            files = sorted(path for path in (RESOURCES / folder).iterdir() if not path.name.startswith("."))
            assert files, f"{RESOURCES / folder} is empty: run `make ios`"
            for path in files:
                tar.add(path, f"{folder}/{path.name}", filter=plain)
    with packed.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    (ROOT / "ios/resources.sha256").write_text(digest + "\n")
    print(f"OK    {digest}  {packed.stat().st_size / 1e6:.0f} MB")
    if remote:
        subprocess.run(["wrangler", "r2", "object", "put", f"lerping-private-media/ios/{digest}", "--file", packed,
                        "--content-type", "application/x-tar", "--remote"], cwd=ROOT / "platform", check=True)


if __name__ == "__main__":
    main("--remote" in sys.argv[1:])
