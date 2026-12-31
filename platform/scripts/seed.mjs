#!/usr/bin/env node
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs, promisify } from "node:util";
import { SLUG, plain, posterSize } from "../src/listings.js";
import { makeCard } from "./card.mjs";

// Puts what the app ships on the platform: a listing for every built-in
// collection and screensaver, and the catalogue submissions are checked
// against. The input is the whole truth. What it no longer names stops being
// shown, what it names again comes back, and votes are never read or written,
// so running it twice changes nothing.

const PLATFORM = fileURLToPath(new URL("..", import.meta.url));
const SHADERS = fileURLToPath(new URL("../../Sources/Shaders/", import.meta.url));
const BUCKET = "lerping-private-media", DATABASE = "lerping-platform";

const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");
function sql(value) {
  if (value === null) return "NULL";
  return typeof value === "number" ? String(value) : `'${value.replaceAll("'", "''")}'`;
}
function need(condition, message) { if (!condition) throw new Error(message); }

// `lerping/water`, or the same with its kind in front.
function listingID(kind, id) {
  const slug = typeof id === "string" && id.match(new RegExp(`^(?:${kind}/)?lerping/([^/]+)$`))?.[1];
  need(slug && SLUG.test(slug), `Not a built-in ${kind} id: ${id}`);
  return `${kind}/lerping/${slug}`;
}

const readJSON = (path) => JSON.parse(readFileSync(fileURLToPath(new URL(path, import.meta.url)), "utf8"));
const CAPTURES = readJSON("../../Sources/Splats/captures.json").captures;
const OBJECTS = readJSON("../../Sources/SimReady/assets.json");
const RELEASED = readJSON("../../Packaging/release-allowlist.json").captures;
const source = (shader) => readFileSync(join(SHADERS, `${shader}.metal`), "utf8");
const data = (shader) => source(shader).match(/^\s*\/\/\s*lerp-data:\s*(\S+)/m)?.[1].split(":") ?? [];

/// Why a shader's still may not leave this Mac, or null when it may. A capture
/// is held to what the release may ship, because a still of it is a copy too.
export function barred(shader) {
  if (/^\s*\/\/\s*lerp-requires:.*\bminecraft\b/im.test(source(shader))) return "drawn with Minecraft's textures";
  const [kind, , capture] = data(shader);
  if (kind === "image") return "may show this Mac's own pictures";
  if (kind === "splat" && !Object.hasOwn(RELEASED, capture)) return "capture not licensed for release";
  return null;
}

/// Whose capture or objects a screensaver shows, which their license asks to be said beside it.
export function credit(shader) {
  const [kind, , capture] = data(shader);
  if (kind === "simready") return `SimReady objects by ${OBJECTS.author}, ${OBJECTS.license}`;
  if (kind !== "splat") return "";
  const { title, author, license } = CAPTURES[capture];
  return `${title} by ${author}${license === "none" ? "" : `, ${license}`}`;
}

/// The SQL, the bytes it refers to, and the posters that were left out.
export function buildSeed(input, { poster = () => null, card = makeCard, isBarred = barred, creditOf = credit } = {}) {
  const blobs = new Map(), skipped = [], listings = [];
  const titles = new Map(input.screensavers.map((entry) => [entry.shader, entry.title]));
  need(titles.size === input.screensavers.length, "A shader is listed twice");

  // The page of a collection with no poster shows its first screensaver that has
  // one, and so does its card.
  const slugs = new Map(input.screensavers.map((entry) => [entry.shader, listingID("screensaver", entry.id).split("/")[2]]));
  const firstOf = (shaders) => shaders.filter((shader) => !isBarred(shader)).map((shader) => poster(slugs.get(shader))).find(Boolean) ?? null;

  function add(kind, entry, summary, shows, items) {
    const id = listingID(kind, entry.id), slug = id.split("/")[2];
    need(plain(entry.title, 80), `${id} needs a title`);
    need(summary === "" || plain(summary, 160), `${id} has an invalid summary`);
    need(!listings.some((other) => other.id === id), `${id} is listed twice`);
    let picture = poster(slug);
    const why = picture && isBarred(shows);
    if (why) { skipped.push(`${slug}.jpg: ${why}`); picture = null; }
    // One directory of <slug>.jpg cannot say which kind a shared name is for.
    need(!picture || !listings.some((other) => other.slug === slug && other.poster), `${slug}.jpg would serve two listings`);
    const size = picture && posterSize(picture);
    const digest = picture && sha256(picture);
    const preview = card({ title: entry.title, summary, owner: "Lerping@Home", poster: picture ?? firstOf(items.map((item) => item.shader)) });
    if (picture) blobs.set(digest, picture);
    blobs.set(sha256(preview), preview);
    listings.push({ id, kind, slug, tier: entry.tier ?? null, title: entry.title, summary, items: JSON.stringify(items),
      poster: digest, width: size?.width ?? null, height: size?.height ?? null, card: sha256(preview) });
    return id;
  }

  const whole = (shader) => {
    need(titles.has(shader), `No screensaver called ${shader}`);
    return { title: titles.get(shader), shader, preset: "*", source: null };
  };
  const tiers = ["recommended", "extra"];
  for (const entry of input.collections) need(tiers.includes(entry.tier), `${entry.id} has an unknown tier: ${entry.tier}`);
  const collections = [...input.collections].sort((a, b) => tiers.indexOf(a.tier) - tiers.indexOf(b.tier));
  for (const entry of collections) add("collection", entry, entry.summary, entry.cover.shader, entry.shaders.map(whole));
  const catalogue = input.screensavers.map((entry) => {
    need(SLUG.test(entry.shader), `Not a shader name: ${entry.shader}`);
    const id = add("screensaver", entry, creditOf(entry.shader), entry.shader, [whole(entry.shader)]);
    const shelf = entry.collection ? listingID("collection", entry.collection) : null;
    need(!shelf || listings.some((other) => other.id === shelf), `${id} is in ${shelf}, which is not listed`);
    return `INSERT INTO catalogue (shader, title, listing_id, collection_id, presets)
  VALUES (${[entry.shader, entry.title, id, shelf, JSON.stringify(entry.presets)].map(sql).join(", ")});`;
  });

  const now = "strftime('%Y-%m-%dT%H:%M:%fZ', 'now')";
  const statements = [...blobs].map(([digest, bytes]) =>
    `INSERT INTO blobs (sha256, size) VALUES (${sql(digest)}, ${bytes.length}) ON CONFLICT(sha256) DO NOTHING;`);
  listings.forEach((row, position) => {
    const id = sql(row.id), latest = `(SELECT MAX(version) FROM listing_versions WHERE listing_id = ${id})`;
    statements.push(
      `INSERT INTO listings (id, kind, owner, slug, built_in) VALUES (${id}, ${sql(row.kind)}, 'lerping', ${sql(row.slug)}, 1) ON CONFLICT(id) DO NOTHING;`,
      // A new version only when the words, the contents or the poster changed.
      `INSERT INTO listing_versions (listing_id, version, state, title, summary, items, poster, poster_width, poster_height, created_at, reviewed_at)
  SELECT ${id}, COALESCE(${latest}, 0) + 1, 'approved', ${[row.title, row.summary, row.items, row.poster, row.width, row.height].map(sql).join(", ")}, ${now}, ${now}
  WHERE NOT EXISTS (SELECT 1 FROM listing_versions WHERE listing_id = ${id} AND version = ${latest}
    AND title = ${sql(row.title)} AND summary = ${sql(row.summary)} AND items = ${sql(row.items)} AND poster IS ${sql(row.poster)});`,
      `UPDATE listings SET position = ${position}, tier = ${sql(row.tier)}, version = ${latest}, approved_at = COALESCE(approved_at, ${now}),
  updated_at = CASE WHEN version = ${latest} THEN updated_at ELSE ${now} END WHERE id = ${id};`,
      `UPDATE listing_versions SET card = ${sql(row.card)} WHERE listing_id = ${id} AND version = ${latest};`,
      ...[row.poster, row.card].filter(Boolean).map((digest) =>
        `INSERT INTO listing_blobs (listing_id, version, sha256, content_type) VALUES (${id}, ${latest}, ${sql(digest)}, 'image/jpeg') ON CONFLICT DO NOTHING;`));
  });
  statements.push(
    `UPDATE listings SET version = 0 WHERE built_in = 1 AND id NOT IN (SELECT value FROM json_each(${sql(JSON.stringify(listings.map((row) => row.id)))}));`,
    "DELETE FROM catalogue;", ...catalogue);
  return { sql: statements.join("\n") + "\n", blobs, skipped, listings: listings.length, posters: [...new Set(listings.map((row) => row.poster).filter(Boolean))],
    without: listings.filter((row) => !row.poster).map((row) => row.id) };
}

async function main() {
  const { values, positionals } = parseArgs({ allowPositionals: true, options: {
    posters: { type: "string" }, out: { type: "string" }, local: { type: "boolean" }, remote: { type: "boolean" },
  } });
  if (positionals.length !== 1 || (values.local && values.remote)) {
    console.error("usage: seed.mjs <collections.json> [--posters DIR] [--out DIR] [--local | --remote]\n" +
      "Writes seed.sql and blobs/ to DIR (platform/.seed). --local or --remote also applies them with wrangler.");
    process.exit(2);
  }
  const input = JSON.parse(readFileSync(positionals[0], "utf8"));
  need(!values.posters || existsSync(values.posters), `No such directory: ${values.posters}`);
  const poster = (slug) => {
    const path = values.posters && join(values.posters, `${slug}.jpg`);
    return path && existsSync(path) ? readFileSync(path) : null;
  };
  const seed = buildSeed(input, { poster });
  const out = resolve(values.out ?? join(PLATFORM, ".seed")), files = join(out, "blobs");
  rmSync(files, { recursive: true, force: true });
  mkdirSync(files, { recursive: true });
  for (const [digest, bytes] of seed.blobs) writeFileSync(join(files, digest), bytes);
  writeFileSync(join(out, "seed.sql"), seed.sql);
  console.log(`${seed.listings} listings, ${seed.blobs.size} pictures in ${out}`);
  if (seed.skipped.length) console.log(`Not uploaded:\n  ${seed.skipped.join("\n  ")}`);
  const hover = readJSON("../src/hover.json"), still = seed.posters.filter((digest) => !hover[digest]).length;
  if (still) console.log(`${still} posters have no clip to play under the pointer: run make platform-hover, then deploy`);
  if (seed.without.length) console.log(`${seed.without.length} without a poster: ${seed.without.map((id) => id.split("/")[2]).join(", ")}`);
  if (!values.local && !values.remote) return;

  const where = values.remote ? "--remote" : "--local";
  const wrangler = (...args) => promisify(execFile)("wrangler", [...args, where], { cwd: PLATFORM });
  // Bytes first: a listing must never name a picture that is not there yet.
  const waiting = [...seed.blobs.keys()];
  const uploadNext = async () => {
    for (let digest = waiting.pop(); digest; digest = waiting.pop()) {
      await wrangler("r2", "object", "put", `${BUCKET}/${digest}`, "--file", join(files, digest), "--content-type", "image/jpeg");
    }
  };
  // Local R2 is one SQLite file and one wrangler at a time.
  await Promise.all(Array.from({ length: values.remote ? 6 : 1 }, uploadNext));
  await wrangler("d1", "execute", DATABASE, "--file", join(out, "seed.sql"), "--yes");
  console.log("Applied.");
}
if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
