#!/bin/sh
# A clip of every screensaver whose assets the app downloads, for the app to
# show before it has them: what Welcome plays for a collection still to come.
# `make showcase` runs this.
#
#   scripts/showcase.sh build/LerpRecord build/showcase
set -eu
recorder=$1 out=$2
raw=$out/raw
rm -rf "$raw"
mkdir -p "$raw"
"$recorder" "$raw" --list > "$raw/looks"
for file in Sources/Shaders/splat-*.metal Sources/Shaders/simready-*.metal; do
	shader=$(basename "$file" .metal)
	[ "$out/$shader.mp4" -nt "$file" ] && continue
	# The first look a shader lists is the one it is known by.
	look=$(grep -m1 -E "^$shader(/|\$)" "$raw/looks")
	"$recorder" "$raw" --size 1200x800 --fps 30 --start 5 --seconds 9 --only "$look" > /dev/null
	clip=$raw/$(printf %s "$look" | tr ' ' _ | sed 's,/,--,g').mp4
	# The end fades into the second before the start, so it goes round without a jump.
	ffmpeg -v error -y -i "$clip" -an -filter_complex \
		"split[a][b];[a]trim=1:9,setpts=PTS-STARTPTS[body];[b]trim=0:1,setpts=PTS-STARTPTS[before];[body][before]xfade=duration=1:offset=7" \
		-c:v libx265 -preset slow -crf 25 -maxrate 3M -bufsize 6M -pix_fmt yuv420p -tag:v hvc1 -x265-params log-level=error \
		-movflags +faststart "$out/$shader.mp4"
	rm "$clip"
	echo "$shader  $(($(stat -f %z "$out/$shader.mp4") / 1000)) KB"
done
rm -rf "$raw"
