#!/bin/sh
# Type-checks the playground, the saver and LerpPreview, all three at once.
#
# About half a minute, and nothing else: no bundle, no GPU, no still baking, no
# window. `make playground-build` and `make saver-build` render every gallery
# still, which is the wrong price for "does this compile" and an unusable one
# when several worktrees ask at the same time.
#
# This is compile evidence only. It never completes a saver or playground task;
# see "Deployment is part of done" in CLAUDE.md.
set -u
cd "$(dirname "$0")/.."

main="$(git rev-parse --path-format=absolute --git-common-dir)"
main="${main%/.git}"
midi="Sources/MIDIDeps/.build/out/Products/Release"
[ -d "$midi" ] || midi="$main/$midi"
[ -d "$midi" ] || { echo "typecheck: no MIDI modules; run 'make midi-deps' in the main checkout" >&2; exit 1; }

sdk="$(xcrun --show-sdk-path --sdk macosx)"
logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

check() { # name, then swiftc arguments
    name="$1"; shift
    xcrun swiftc -typecheck -parse-as-library -target arm64-apple-macos14.0 \
        -sdk "$sdk" -module-name "$name" "$@" >"$logs/$name" 2>&1
    echo $? >"$logs/$name.status"
}
check LerpPlayground -I "$midi" Sources/LerpCore/*.swift Sources/Playground/*.swift &
check LerpSaver Sources/LerpCore/*.swift Sources/Saver/LerpSaverView.swift &
community="$(ls Sources/Playground/Community*.swift | grep -v /CommunityLive.swift)"
check LerpPreview Sources/LerpCore/*.swift Sources/Preview/*.swift $community \
    Sources/Playground/PublishDraft.swift Sources/Playground/PublishPoster.swift \
    Sources/Playground/ImportReview.swift &
wait

failed=0
for name in LerpPlayground LerpSaver LerpPreview; do
    if [ "$(cat "$logs/$name.status")" = 0 ]; then
        echo "OK    $name"
    else
        failed=1
        echo "FAIL  $name"
        grep -A4 -E 'error:' "$logs/$name" || cat "$logs/$name"
    fi
done
exit $failed
