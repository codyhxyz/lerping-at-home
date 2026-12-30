#!/usr/bin/env node
import { execFile, execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { barred } from "./seed.mjs";

// What a poster plays under the pointer.
//
//   node platform/scripts/hover.mjs build/LerpRecord build/collections.json build/posters <--local | --remote>
//
// A clip belongs to a poster's bytes, not to a name: platform/src/hover.json
// maps the poster's digest to the clip's. So a poster drawn again has no clip
// until this runs again, and only those are recorded. Each clip starts on the
// very frame its poster is, and its end fades into the second before that
// frame, so it goes round without a jump. `make platform-hover` runs this.

const PLATFORM = fileURLToPath(new URL("..", import.meta.url));
const MANIFEST = join(PLATFORM, "src", "hover.json");
const POSTER = { width: 640, height: 960, time: 6, seed: 0.37 }; // RotationThumbnails.Recipe.poster
const FADE = 1, LENGTH = 8; // seconds
const ALIKE = 0.9;          // SSIM of a clip's first frame and its poster

const [recorder, listing, posters, where] = process.argv.slice(2);
if (!posters || !["--local", "--remote"].includes(where)) {
  console.error("usage: hover.mjs <LerpRecord> <collections.json> <directory of posters> <--local | --remote>");
  process.exit(2);
}
const digest = (path) => createHash("sha256").update(readFileSync(path)).digest("hex");
const run = (...command) => execFileSync(command[0], command.slice(1), { encoding: "utf8", maxBuffer: 1 << 28, stdio: ["ignore", "pipe", "inherit"] });
const raw = join(PLATFORM, ".seed", "hover", "raw"), out = join(PLATFORM, ".seed", "hover");
rmSync(raw, { recursive: true, force: true });
mkdirSync(raw, { recursive: true });

// The first look a shader lists is the one its poster shows.
const first = new Map();
for (const key of run(resolve(recorder), raw, "--list").trim().split("\n")) {
  const [shader] = key.split("/");
  if (!first.has(shader)) first.set(shader, key);
}
const { collections, screensavers } = JSON.parse(readFileSync(listing, "utf8"));
const shows = new Map([...collections.map(({ id, cover }) => [id, cover.preset ? `${cover.shader}/${cover.preset}` : first.get(cover.shader)]),
  ...screensavers.map(({ id, shader }) => [id, first.get(shader)])]);

const known = existsSync(MANIFEST) ? JSON.parse(readFileSync(MANIFEST, "utf8")) : {}, manifest = {}, waiting = new Map();
for (const [id, look] of shows) {
  const path = join(posters, `${id.split("/").at(-1)}.jpg`);
  if (!existsSync(path) || barred(look.split("/")[0])) continue;
  const poster = digest(path);
  if (known[poster]) manifest[poster] = known[poster];
  else waiting.set(poster, { look, path });
}
console.log(`${Object.keys(manifest).length} posters have their clip, ${waiting.size} to record`);

const failed = [];
for (const [poster, { look, path }] of waiting) {
  run(resolve(recorder), raw, "--size", `${POSTER.width}x${POSTER.height}`, "--fps", "60", "--seed", String(POSTER.seed),
    "--start", String(POSTER.time - FADE), "--seconds", String(LENGTH + FADE), "--only", look);
  const recording = join(raw, `${look.replaceAll("/", "--").replaceAll(" ", "_")}.mp4`), video = join(out, `${poster}.mp4`);
  if (!existsSync(recording)) { failed.push(`${look}: not recorded`); continue; }
  // Tagged sRGB, as the poster is. Safari shows video tagged bt709 paler than the same numbers in a picture.
  run("ffmpeg", "-v", "error", "-y", "-i", recording, "-an", "-filter_complex",
    `[0]scale=480:720:flags=lanczos,split[a][b];[a]trim=${FADE}:${LENGTH + FADE},setpts=PTS-STARTPTS[body];[b]trim=0:${FADE},setpts=PTS-STARTPTS[before];` +
    `[body][before]xfade=duration=${FADE}:offset=${LENGTH - FADE},setparams=color_primaries=bt709:color_trc=iec61966-2-1:colorspace=bt709[v]`,
    "-map", "[v]", "-c:v", "libx264", "-preset", "slow", "-crf", "24", "-maxrate", "3M", "-bufsize", "6M", "-pix_fmt", "yuv420p", "-movflags", "+faststart", video);
  rmSync(recording);
  const compared = run("ffmpeg", "-v", "error", "-i", video, "-i", path, "-filter_complex",
    "[0]trim=end_frame=1,format=yuv420p[a];[1]scale=480:720:flags=lanczos:out_color_matrix=bt709:out_range=tv,format=yuv420p[b];[a][b]ssim=stats_file=-", "-frames:v", "1", "-f", "null", "-");
  const alike = Number(compared.match(/All:([\d.]+)/)[1]);
  console.log(`${look}  ${(readFileSync(video).length / 1e6).toFixed(2)} MB, ${alike.toFixed(3)} like its poster`);
  if (alike < ALIKE) { failed.push(`${look}: its first frame is not its poster (${alike})`); continue; }
  manifest[poster] = digest(video);
}

// Bytes first: a page must never name a clip that is not there yet.
const uploads = [...waiting.keys()].filter((poster) => manifest[poster]);
const next = async () => {
  for (let poster = uploads.pop(); poster; poster = uploads.pop()) {
    await promisify(execFile)("wrangler", ["r2", "object", "put", `lerping-private-media/clips/${manifest[poster]}`,
      "--file", join(out, `${poster}.mp4`), "--content-type", "video/mp4", where], { cwd: PLATFORM });
  }
};
await Promise.all(Array.from({ length: where === "--remote" ? 6 : 1 }, next));
writeFileSync(MANIFEST, `${JSON.stringify(Object.fromEntries(Object.entries(manifest).sort()), null, 2)}\n`);
if (failed.length) { console.error(`No clip:\n  ${failed.join("\n  ")}`); process.exit(1); }
