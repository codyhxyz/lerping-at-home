#!/usr/bin/env python3
"""Collect what the iOS app ships into one folder: shaders, captures, pictures.

Only what Packaging/release-allowlist.json lets a release carry, less the
looks that need this Mac (Minecraft's textures, the critter's day ledger) and
the SimReady objects, which are too much to download to a phone.

Captures go in at the quality they were published at or not at all: one over
MAX_SPLATS is left out and named, never thinned.
"""

import json
from pathlib import Path
import re
import shutil
import sys

ROOT = Path(__file__).resolve().parent.parent
MAX_SPLATS = 1_500_000
MAC_ONLY = {"critter"}


def directive(source, name):
    match = re.search(rf"^\s*//\s*{name}:\s*(.*)$", "\n".join(source.splitlines()[:40]), re.M)
    return match[1].strip() if match else ""


def main(out, splats, images):
    allow = json.loads((ROOT / "Packaging/release-allowlist.json").read_text())
    licensed = {name for names in allow["shaders_by_license"].values() for name in names}
    for folder in ("Shaders", "Splats", "Images"):
        shutil.rmtree(out / folder, ignore_errors=True)
        (out / folder).mkdir(parents=True)
    shipped, large = 0, []
    for path in sorted((ROOT / "Sources/Shaders").glob("*.metal")):
        source = path.read_text(encoding="utf-8")
        data = directive(source, "lerp-data").split(":")
        if data[0] == "splat":
            capture = data[2]
            if capture not in allow["captures"]:
                continue
            archive = splats / f"{capture}.lsplat"
            header = archive.open("rb").read(12)
            assert header[:4] == b"LSPL", f"{archive} is not a capture"
            count = int.from_bytes(header[8:12], "little")
            if count > MAX_SPLATS:
                large.append(f"{path.stem} ({count / 1e6:.1f}M)")
                continue
            shutil.copy2(archive, out / "Splats")
            for keys in splats.glob(f"{capture}.path.json"):
                shutil.copy2(keys, out / "Splats")
        elif path.stem not in licensed or path.stem in MAC_ONLY or {"minecraft", "simready"} & set(directive(source, "lerp-requires").split()):
            continue
        shutil.copy2(path, out / "Shaders")
        shipped += 1
    for picture in images.glob("*.png"):
        shutil.copy2(picture, out / "Images")
    print(f"OK    {shipped} screensavers -> {out}")
    if large:
        print(f"OUT   captures over {MAX_SPLATS / 1e6:.1f}M splats: {', '.join(large)}")


if __name__ == "__main__":
    main(*(Path(arg) for arg in sys.argv[1:4]))
