#!/bin/sh
# Xcode Cloud runs this after cloning. The captures and the cards' pictures are
# not in git: fetch the archive `make ios-pack REMOTE=1` made, by its hash.
set -eu
cd "$(dirname "$0")/../.."

hash=$(cat ios/resources.sha256)
out=build/ios/Resources
mkdir -p "$out"
curl -fsS --retry 3 -o build/ios/resources.tar "https://lerping.codyh.xyz/ios/$hash.tar"
echo "$hash  build/ios/resources.tar" | shasum -a 256 -c -
tar -xf build/ios/resources.tar -C "$out"

# The archive carries the shaders its pictures were drawn from. If git has
# moved on, the app would show one thing on the card and draw another.
for shader in "$out"/Shaders/*.metal; do
    cmp "$shader" "Sources/Shaders/$(basename "$shader")" || {
        echo "error: $(basename "$shader") changed since the archive was packed. Run: make ios ios-pack REMOTE=1"
        exit 1
    }
done
