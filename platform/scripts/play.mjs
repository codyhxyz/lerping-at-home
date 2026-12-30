#!/usr/bin/env node
import { execFile, execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { ShaderError, compile } from "./msl.mjs";
import { checkAll } from "./play-check.mjs";
import { barred, credit } from "./seed.mjs";

// Which screensavers play on the site, and what the browser is given for each.
//
//   node platform/scripts/play.mjs build/LerpPreview build/splats [--local | --remote]
//
// The app says what it has (`--web-json`) and draws every look of it. Each
// shader is compiled for the browser from the same source (msl.mjs), drawn in
// headless Chrome, and held to the app's own pictures. The ones that match go
// in platform/src/play.json, which is what the site believes; everything else
// gets the icon that says it needs the app. With --local or --remote the files
// are uploaded too. `make platform-play` runs this.

const PLATFORM = fileURLToPath(new URL("..", import.meta.url));
const MANIFEST = join(PLATFORM, "src", "play.json");
const SOURCE = "https://github.com/codyhxyz/lerping-at-home/blob/main/Sources/Shaders";
const LARGEST = 40e6; // bytes of capture to ask of someone who pressed Play
const APART = 0.5;    // out of 255, on average: the most a look may differ
const MOMENTS = [{ width: 960, height: 600, time: 20, seed: 0.3 }, { width: 600, height: 960, time: 137, seed: 0.71 }];

const [preview, captures, where] = process.argv.slice(2);
if (!captures || !["--local", "--remote", undefined].includes(where)) {
  console.error("usage: play.mjs <LerpPreview> <directory of captures> [--local | --remote]");
  process.exit(2);
}
const digest = (bytes) => createHash("sha256").update(bytes).digest("hex");
const out = join(PLATFORM, ".seed", "play"), needsApp = new Map(), pieces = new Map(), files = new Map();
rmSync(out, { recursive: true, force: true });
mkdirSync(join(out, "different"), { recursive: true });
const app = (...args) => execFileSync(resolve(preview), args, { maxBuffer: 1 << 28, stdio: ["ignore", "pipe", "inherit"] });

for (const { source, params, data, camera, ...shader } of JSON.parse(app("--web-json"))) {
  const { name } = shader, [kind, move, id] = data?.split(":") ?? [];
  const path = kind === "splat" && join(captures, `${id}.lsplat`);
  const reason = barred(name) ?? (path && move === "path" ? "its camera flies a path" : null) ??
    (path && statSync(path).size > LARGEST ? `its capture is ${Math.round(statSync(path).size / 1e6)} MB` : null);
  if (reason) { needsApp.set(name, reason); continue; }
  // The .metal file says whose work it is and under what license.
  const piece = { ...shader, source: `${SOURCE}/${name}.metal`, ...(data && { data, camera }), ...(path && { credit: credit(name) }) };
  // What a hand on the picture may move, and how far.
  piece.hand = Object.fromEntries(params.filter((p) => ["yaw", "pitch", "magnify"].includes(p.name)).map((p) => [p.name, [p.min, p.max]]));
  try { Object.assign(piece, compile(source)); }
  catch (error) {
    if (!(error instanceof ShaderError)) throw error;
    needsApp.set(name, error.message);
    continue;
  }
  if (path) {
    const bytes = readFileSync(path), file = `${digest(bytes)}.lsplat`;
    files.set(file, { path: resolve(path), type: "application/octet-stream" });
    piece.features.push("shader-f16"); // docs/play/splat.js
    piece.capture = { url: `/play/${file}`, size: bytes.length };
  }
  pieces.set(name, piece);
}

const worst = new Map();
for (const [i, frame] of MOMENTS.entries()) {
  const natives = join(out, `app-${i}`);
  app("--snapshot", natives, "--looks", "--no-captions", "--shader", [...pieces.keys()].join(","),
    "--size", `${frame.width}x${frame.height}`, "--time", String(frame.time), "--seed", String(frame.seed));
  const results = await checkAll(pieces, { natives, captures: (file) => files.get(file).path, shots: join(out, "different"), frame, show: APART });
  for (const [name, { error, looks = [] }] of results) {
    const off = looks.reduce((most, look) => look.block > most.block ? look : most, { block: 0 });
    worst.set(name, Math.max(worst.get(name) ?? 0, off.block));
    if (error) needsApp.set(name, error);
    else if (off.block > APART) needsApp.set(name, `${off.look ?? "its own look"} is ${off.block.toFixed(2)} out of 255 from the app's, at ${frame.time} s`);
  }
}

const manifest = {};
for (const [name, piece] of pieces) {
  if (needsApp.has(name)) continue;
  const text = JSON.stringify(piece), path = join(out, `${digest(text)}.json`);
  writeFileSync(path, text);
  files.set(`${digest(text)}.json`, { path, type: "application/json" });
  manifest[name] = { piece: digest(text), ...(piece.capture && { bytes: piece.capture.size }), ...(piece.features.length && { features: piece.features }) };
}
console.log(`${Object.keys(manifest).length} play in a browser. The furthest from the app is ${Math.max(...Object.keys(manifest).map((name) => worst.get(name))).toFixed(2)} out of 255.`);
for (const [name, reason] of needsApp) console.log(`  ${name} needs the app: ${reason.split("\n")[0]}`);
const lost = existsSync(MANIFEST) ? Object.keys(JSON.parse(readFileSync(MANIFEST, "utf8"))).filter((name) => !manifest[name]) : [];
if (lost.length) {
  console.error(`These played and no longer do: ${lost.join(", ")}. The pictures are in ${join(out, "different")}.\nIf that is right, take them out of ${MANIFEST} and run this again.`);
  process.exit(1);
}

const used = new Set([...pieces].filter(([name]) => manifest[name]).flatMap(([name, piece]) => [`${manifest[name].piece}.json`, piece.capture?.url.split("/").at(-1)]));
if (where) {
  const waiting = [...files].filter(([file]) => used.has(file)), put = promisify(execFile);
  await Promise.all(Array.from({ length: 6 }, async () => {
    for (let next; (next = waiting.pop());) {
      const [file, { path, type }] = next;
      await put("wrangler", ["r2", "object", "put", `lerping-private-media/play/${file.split(".")[0]}`, "--file", path, "--content-type", type, where], { cwd: PLATFORM });
    }
  }));
  console.log(`Uploaded ${used.size - Number(used.has(undefined))} files.`);
}
writeFileSync(MANIFEST, `${JSON.stringify(manifest, null, 2)}\n`);
