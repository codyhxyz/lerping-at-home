#!/bin/sh
# Xcode Cloud runs this after cloning. The captures are not in git and the stills
# need a GPU, so fetch what `make mac-pack REMOTE=1` put away, by its hashes.
set -eu
cd "$(dirname "$0")/.."
python3 -I scripts/release-pack.py --fetch
