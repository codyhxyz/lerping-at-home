#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

// What the homepage plays: one recording for each built-in collection that can
// have one. Nothing drawn with Minecraft's textures may leave this Mac, so
// that collection has none. A splat needs a capture the release may ship.
//
//   LerpRecord RAW --size 1920x1080 --fps 60 --start 12 --seconds 14 --only <look> ...
//   node platform/scripts/clips.mjs RAW [--local | --remote]
//
// LerpRecord is launch-video/recorder/RecordMain.swift compiled with
// Sources/LerpCore. This encodes its files for the web, writes
// platform/src/clips.json, and with --local or --remote uploads them.

const CLIPS = {
  scenes: ["dusk-terrain", "Golden Hour"],
  splats: ["splat-castle"],
  simulations: ["ink-fluid"],
  abstract: ["gem-smoke", "Fire"],
  fractals: ["mandelbulb"],
  gradients: ["agate", "Malachite"],
  patterns: ["waves", "Tangled up"],
  simready: ["simready-spill", "Bakery"],
};

const PLATFORM = fileURLToPath(new URL("..", import.meta.url));
const [raw, where] = process.argv.slice(2);
if (!raw || !["--local", "--remote", undefined].includes(where)) {
  console.error("usage: clips.mjs <directory of recordings> [--local | --remote]");
  process.exit(2);
}
const out = join(PLATFORM, ".seed", "clips");
mkdirSync(out, { recursive: true });
const ffmpeg = (...args) => execFileSync("ffmpeg", ["-v", "error", "-y", ...args], { stdio: "inherit" });
const digest = (path) => createHash("sha256").update(readFileSync(path)).digest("hex");

const manifest = {};
for (const [collection, look] of Object.entries(CLIPS)) {
  const recording = join(raw, `${look.join("--").replaceAll(" ", "_")}.mp4`);
  if (!existsSync(recording)) throw new Error(`No recording: ${recording}`);
  const video = join(out, `${collection}.mp4`), still = join(out, `${collection}.jpg`);
  ffmpeg("-i", recording, "-an", "-c:v", "libx264", "-preset", "slow", "-crf", "25", "-maxrate", "5M", "-bufsize", "10M",
    "-pix_fmt", "yuv420p", "-movflags", "+faststart", video);
  // The first frame, so the picture does not jump when the video starts.
  ffmpeg("-i", video, "-frames:v", "1", "-q:v", "4", still);
  manifest[collection] = { shader: look[0], look: look[1] ?? null, video: digest(video), still: digest(still) };
  if (!where) continue;
  for (const [path, type] of [[video, "video/mp4"], [still, "image/jpeg"]]) {
    execFileSync("wrangler", ["r2", "object", "put", `lerping-private-media/clips/${digest(path)}`, "--file", path, "--content-type", type, where],
      { cwd: PLATFORM, stdio: ["ignore", "ignore", "inherit"] });
  }
}
writeFileSync(join(PLATFORM, "src", "clips.json"), `${JSON.stringify(manifest, null, 2)}\n`);
console.log(manifest);
