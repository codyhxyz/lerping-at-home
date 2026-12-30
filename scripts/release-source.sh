#!/bin/bash
# Adds the AGPL Corresponding Source to a published release.
#
# Usage: scripts/release-source.sh v0.1.0
#
# The archive GitHub makes of a tag leaves out what is not in git: the shaders'
# upstream submodule, the pinned Swift packages and MediaPipe's own source.
set -euo pipefail
TAG="${1:?usage: scripts/release-source.sh <tag>}"
cd "$(dirname "$0")/.."
git fetch --quiet --tags origin
COMMIT="$(git rev-parse "$TAG^{commit}")"
NAME="Lerping-${TAG#v}-source"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/$NAME"

git archive "$COMMIT" | tar -xf - -C "$WORK/$NAME"
cd "$WORK/$NAME"
fetch() { # url commit folder
    mkdir -p "$3"
    curl -fsSL --retry 3 "https://codeload.github.com/$1/tar.gz/$2" | tar -xzf - --strip-components 1 -C "$3"
}
fetch paper-design/shaders "$(git -C "$OLDPWD" rev-parse "$COMMIT:third_party/paper-shaders")" third_party/paper-shaders
python3 -I - > "$WORK/pins" <<'P'
import json
for pin in json.load(open("Sources/MIDIDeps/Package.resolved"))["pins"]:
    print(pin["location"].removeprefix("https://github.com/"), pin["state"]["revision"], pin["identity"])
P
while read -r repo revision identity; do fetch "$repo" "$revision" "third_party/swiftpm/$identity"; done < "$WORK/pins"

# MediaPipe's npm release has no commit in it. This is the one its tag names.
[ "$(awk '$1 == "MEDIAPIPE_VERSION" { print $3 }' Makefile)" = 0.10.35 ] || {
    echo "MEDIAPIPE_VERSION changed: put the commit of its tag here" >&2; exit 1; }
fetch google-ai-edge/mediapipe f8ef212d5c962c0e853db7e59d217056b187084b third_party/mediapipe

cat > RELEASE-SOURCE.txt <<T
Lerping@Home $TAG, commit $COMMIT.
README.md says how to build it. The captures and models are media under their own
licences, listed in NOTICE.txt; Packaging/release-resources.sha256 has the hash of each.
T
cd "$OLDPWD"
tar -czf "$WORK/$NAME.tar.gz" -C "$WORK" "$NAME"
gh release upload "$TAG" "$WORK/$NAME.tar.gz"
echo "Added $NAME.tar.gz to $TAG"
