import { accountFor, isAdmin, newToken } from "./auth.js";
import { sha256 } from "./canonical.js";
import { isSPDX } from "./licenses.js";
import { headers, json } from "./postcards.js";
import { DIGEST, HTTPError, check, decodeBase64, decodeUpload, jpegSize, object, presetNames, rate, requestJSON, store, text } from "./records.js";

// Collections and screensavers people publish, install and vote on. The routes
// and shapes are docs/collections.md's; change them there first.

const NAME = "[a-z0-9][a-z0-9-]{0,38}[a-z0-9]";
export const SLUG = new RegExp(`^${NAME}$`);
const LISTING = new RegExp(`^(?:collection|screensaver)/${NAME}/${NAME}$`);
const LISTING_ROUTE = new RegExp(`^/api/v1/listings/((?:collection|screensaver)/${NAME}/${NAME})$`);
const OPINION_ROUTE = new RegExp(`^/api/v1/opinions/((?:collection|screensaver)/${NAME}/${NAME})$`);
const INSTALL_ROUTE = new RegExp(`^/api/v1/installs/((?:collection|screensaver)/${NAME}/${NAME})$`);
const ADMIN_BLOB = /^\/api\/v1\/admin\/blobs\/([0-9a-f]{64})$/;

const SOURCE_TYPE = "text/plain; charset=utf-8";
const PAGE = 30;
const ORDER = { top: ["score", "favorites", "installs", "id"], new: ["approved_at", "id"] };
// From one account, and from everyone: a queue nobody could read through is no
// queue, and what waits in it is the only unread work that takes up room.
const MAX_WAITING = 10;
const MAX_QUEUE = 500;
const QUEUE_PAGE = 50;
// Names a stranger could pass for this project with. `lerping` owns what the
// app ships, and the schema will not have it on an account either.
const RESERVED = /^(?:lerping.*|admin|administrator|moderator|official|staff|support|help|system|security)$/;

export const isListing = (id) => typeof id === "string" && LISTING.test(id);
export const blobPath = (digest) => digest && `/api/v1/blobs/${digest}`;
export const pagePath = ({ kind, owner, slug }) => `/${kind === "collection" ? "c" : "s"}/${owner}/${slug}`;

// Shown inside other people's sentences and next to other people's names, so a
// character that reorders or breaks the line around it is refused outright, and
// so is text with nothing in it to see.
export const plain = (value, max) => text(value, max) && !/[\p{Bidi_C}\p{Zl}\p{Zp}]/u.test(value) && /[^\p{C}\p{Z}]/u.test(value);

// The app finds a preset by its name and does not tidy it first, so this is
// exactly what the app takes (Community.isPresetName). A page with one listing it
// cannot read is a page it cannot show.
const presetName = (value) => plain(value, 120) && !/[\p{Cf}\p{Co}"]/u.test(value) &&
  !["DEFAULTS", "*"].includes(value.trim().toUpperCase()) && !/^\/|(?:^|\/)\.\.?(?:\/|$)/.test(value);

const counts = ({ likes, favorites, installs }) => ({ likes, favorites, installs });
const listing = (row) => ({
  id: row.id, kind: row.kind, owner: row.owner, slug: row.slug, title: row.title, summary: row.summary,
  poster: blobPath(row.poster), builtIn: row.built_in === 1, version: row.version,
  updatedAt: row.updated_at.replace(/\.\d+Z$/, "Z"), counts: counts(row), items: JSON.parse(row.items),
});

export async function findListing(ctx, id) {
  const row = await ctx.db.prepare("SELECT * FROM public_listings WHERE id = ?").bind(id).first();
  if (row) return { status: 200, row };
  const withdrawn = await ctx.db.prepare(`SELECT 1 FROM listings l JOIN withdrawn_versions w
    ON w.listing_id = l.id AND w.version = l.version WHERE l.id = ?`).bind(id).first();
  return { status: withdrawn ? 410 : 404 };
}
export async function requireListing(ctx, id) {
  const { status, row } = await findListing(ctx, id);
  check(row, status === 410 ? "This listing was withdrawn" : "Listing not found", status);
  return row;
}

// A cursor carries the last row's sort values, not a position or a row to look
// up, so listings arriving, leaving or being voted on elsewhere never shift the
// next page.
const SORTS = { ...ORDER, queue: ["created_at", "listing_id"] };
function readCursor(sort, cursor) {
  try {
    const [from, ...values] = JSON.parse(atob(cursor.replace(/-/g, "+").replace(/_/g, "/")));
    if (from === sort && values.length === SORTS[sort].length &&
        values.every((value) => typeof value === "string" || Number.isFinite(value))) return values;
  } catch { /* Not one of ours. */ }
  throw new HTTPError(400, "Invalid cursor");
}
const writeCursor = (sort, row) => btoa(JSON.stringify([sort, ...SORTS[sort].map((column) => row[column])]))
  .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

const MATCHES = "instr(lower(p.title || ' ' || p.summary || ' ' || p.owner || '/' || p.slug || ' ' || COALESCE(s.title, '') || ' ' || c.presets), lower(?)) > 0";

/// The shipped screensavers with `q` in their name, credit, collection or
/// looks, in the order their collections come, each with its collection.
export async function searchShipped(ctx, q) {
  const { results } = await ctx.db.prepare(`SELECT p.*, s.title AS shelf_title, s.kind AS shelf_kind, s.owner AS shelf_owner, s.slug AS shelf_slug
    FROM catalogue c JOIN public_listings p ON p.id = c.listing_id LEFT JOIN public_listings s ON s.id = c.collection_id
    ${q ? `WHERE ${MATCHES}` : ""} ORDER BY s.position IS NULL, s.position, p.position`).bind(...(q ? [q] : [])).all();
  return results;
}

/// All that one author has on show, the best liked first and the app's in its own order.
export async function byOwner(ctx, owner) {
  const { results } = await ctx.db.prepare(`SELECT * FROM public_listings WHERE owner = ?
    ORDER BY position, score DESC, favorites DESC, installs DESC, id DESC`).bind(owner).all();
  return results;
}

/// `shaders`, when given, leaves only screensavers that are one of these as shipped.
export async function browse(ctx, { kind, sort, q, cursor, shaders = null }) {
  check(!kind || ["collection", "screensaver"].includes(kind), "Unknown kind");
  check(Object.hasOwn(ORDER, sort), "Unknown sort");
  check(q.length <= 80, "Search is too long");
  const columns = ORDER[sort], where = ["built_in = 0"], values = [];
  if (kind) { where.push("kind = ?"); values.push(kind); }
  if (q.trim()) {
    where.push("instr(lower(title || ' ' || summary || ' ' || owner || '/' || slug), lower(?)) > 0");
    values.push(q.trim());
  }
  if (shaders) {
    where.push("items ->> '$[0].source' IS NULL AND items ->> '$[0].shader' IN (SELECT value FROM json_each(?))");
    values.push(JSON.stringify(shaders));
  }
  if (cursor) {
    where.push(`(${columns}) < (${columns.map(() => "?")})`);
    values.push(...readCursor(sort, cursor));
  }
  const { results } = await ctx.db.prepare(`SELECT * FROM public_listings WHERE ${where.join(" AND ")}
    ORDER BY ${columns.map((column) => `${column} DESC`)} LIMIT ${PAGE + 1}`).bind(...values).all();
  const rows = results.slice(0, PAGE);
  return { rows, next: results.length > PAGE ? writeCursor(sort, rows.at(-1)) : null };
}

// The shipped screensavers these rows name: their titles, their presets, and
// the posters that stand in for work with no picture of its own.
export async function shipped(ctx, rows) {
  const names = rows.flatMap((row) => JSON.parse(row.items)).filter((item) => !item.source).map((item) => item.shader);
  const { results } = await ctx.db.prepare(`SELECT c.shader, c.title, c.presets, p.poster, p.kind, p.owner, p.slug,
      s.kind AS shelf_kind, s.owner AS shelf_owner, s.slug AS shelf_slug, s.title AS shelf_title
    FROM catalogue c JOIN public_listings p ON p.id = c.listing_id LEFT JOIN public_listings s ON s.id = c.collection_id
    WHERE c.shader IN (SELECT value FROM json_each(?))`).bind(JSON.stringify([...new Set(names)])).all();
  return new Map(results.map((row) => [row.shader, row]));
}
export const coverOf = (row, catalogue) => row.poster ??
  JSON.parse(row.items).map((item) => item.source ? null : catalogue.get(item.shader)?.poster).find(Boolean) ?? null;

async function countsFor(ctx, request) {
  const data = await requestJSON(request, 32 * 1024);
  check(object(data, ["ids"]) && Array.isArray(data.ids) && data.ids.length <= 200 && data.ids.every((id) => typeof id === "string"), "Expected up to 200 listing ids");
  const { results } = await ctx.db.prepare(`SELECT id, likes, favorites, installs FROM public_listings
    WHERE id IN (SELECT value FROM json_each(?))`).bind(JSON.stringify(data.ids)).all();
  return json({ counts: Object.fromEntries(results.map((row) => [row.id, counts(row)])) });
}

// Everyone behind one IPv6 connection holds the whole /64, so that is the
// address; a limit on the full 128 bits would be no limit.
export function address(request) {
  const ip = request.headers.get("CF-Connecting-IP") || "local";
  if (!ip.includes(":")) return ip;
  const [head, tail] = ip.split("::").map((side) => side ? side.split(":") : []);
  const groups = tail ? [...head, ...Array(Math.max(0, 8 - head.length - tail.length)).fill("0"), ...tail] : head;
  return groups.slice(0, 4).join(":");
}

async function createAccount(ctx, request) {
  await rate(ctx.env.ACCOUNT_LIMIT, address(request));
  const token = newToken();
  await ctx.db.prepare("INSERT INTO accounts (id, token_sha256) VALUES (?, ?)").bind(crypto.randomUUID(), await sha256(token)).run();
  return json({ token }, 201);
}

async function claimHandle(ctx, request, account) {
  const data = await requestJSON(request, 1024);
  check(object(data, ["handle"]) && typeof data.handle === "string" && SLUG.test(data.handle),
    "A handle is 2 to 40 lowercase letters, digits and hyphens");
  const { handle } = data;
  check(!RESERVED.test(handle), "That handle is taken", 409);
  await ctx.db.prepare("UPDATE OR IGNORE accounts SET handle = ? WHERE id = ? AND handle IS NULL").bind(handle, account.id).run();
  const now = await ctx.db.prepare("SELECT handle FROM accounts WHERE id = ?").bind(account.id).first();
  check(now.handle, "That handle is taken", 409);
  check(now.handle === handle, `Your handle is already ${now.handle}`, 409);
  return json({ handle });
}

async function setOpinion(ctx, request, account, id) {
  const data = await requestJSON(request, 1024);
  check(object(data, ["vote", "favorite"]) && [-1, 0, 1].includes(data.vote) && typeof data.favorite === "boolean", "Invalid opinion");
  await requireListing(ctx, id);
  const [, { results: [row] }] = await ctx.db.batch([
    ctx.db.prepare(`INSERT INTO opinions (account_id, listing_id, vote, favorite) VALUES (?, ?, ?, ?)
      ON CONFLICT(account_id, listing_id) DO UPDATE SET vote = excluded.vote, favorite = excluded.favorite`)
      .bind(account.id, id, data.vote, Number(data.favorite)),
    ctx.db.prepare("SELECT likes, favorites, installs FROM listings WHERE id = ?").bind(id),
  ]);
  return json(counts(row));
}

async function countInstall(ctx, account, id) {
  await requireListing(ctx, id);
  const [, { results: [row] }] = await ctx.db.batch([
    ctx.db.prepare("INSERT INTO installs (account_id, listing_id) VALUES (?, ?) ON CONFLICT DO NOTHING").bind(account.id, id),
    ctx.db.prepare("SELECT likes, favorites, installs FROM listings WHERE id = ?").bind(id),
  ]);
  return json(counts(row));
}

// The spaces that Clang, the app or JavaScript would skip within a line.
const GAP = String.raw`(?:[^\S\r\n]|[\x85\u180E\u200B])*`;
const DIRECTIVE = new RegExp(String.raw`(?:#|%:|\?\?=)${GAP}(?:(?:include(?:_next|_macros)?|import|embed)\b|/\*)`);
const ASSET = new RegExp(String.raw`^${GAP}//${GAP}lerp-data:${GAP}(?:image|splat)\b`, "i");

// What the Mac will compile. The compiler joins a line ending in a backslash
// (or its trigraph) to the next before it looks for a directive, so this does
// too, and it does not try to tell code from comments: a rule that has to
// understand strings and comments is a rule with a way round it. The app holds
// a download to the same rules (Community.problem).
export function metalSource(bytes) {
  check(bytes.length <= 512 * 1024, "Shader source must be 512 KiB or less");
  let source;
  try { source = new TextDecoder("utf-8", { fatal: true }).decode(bytes); }
  catch { throw new HTTPError(400, "Shader source must be UTF-8"); }
  check(!source.includes("\0"), "Shader source must be UTF-8 without NUL");
  const joined = source.replaceAll("??/", "\\").replace(/\\[ \t\v\f]*(?:\r\n|\n\r|\n|\r)/g, "");
  check(!DIRECTIVE.test(joined) && !/__has_include|__has_embed|_Pragma/.test(joined), "Shader source cannot use #include, #import, __has_include or _Pragma");
  check(!source.split(/\r\n|[\n\r]/).some((line) => ASSET.test(line)),
    "A shared shader cannot need an image or a capture");
  return source;
}

export function posterSize(bytes) {
  const size = jpegSize(bytes);
  check(size && bytes.length <= 1024 * 1024, "Poster must be a JPEG of 1 MiB or less");
  check(Math.abs(size.width * 3 / (size.height * 2) - 1) <= 0.02, "Poster must be portrait, 2:3");
  // A megabyte of JPEG can unfold to gigabytes of pixels.
  check(size.height <= 4096, "Poster must be 4096 pixels tall or less");
  return size;
}

function readItems(kind, input) {
  check(Array.isArray(input) && input.length >= 1 && input.length <= 100, "Expected 1 to 100 items");
  const sources = new Map(), seen = new Set();
  const items = input.map((item) => {
    check(object(item, ["title", "shader", "preset", "source"]), "Invalid item");
    // Swift's encoder leaves a nil out rather than writing null.
    const { title, shader, preset = null, source = null } = item;
    check(plain(title, 160), "Invalid item title");
    check(typeof shader === "string" && SLUG.test(shader), "A screensaver's name is 2 to 40 lowercase letters, digits and hyphens");
    check(preset === null || preset === "*" || presetName(preset), "Invalid preset name");
    check(source === null || (typeof source === "string" && DIGEST.test(source)), "Invalid source digest");
    const look = JSON.stringify([shader, preset, source]);
    check(!seen.has(look), `${title} is listed twice`);
    seen.add(look);
    if (source) {
      check((sources.get(shader) ?? source) === source, `${shader} has two different sources`);
      sources.set(shader, source);
    }
    return { title, shader, preset, source };
  });
  check(kind === "collection" || items.every((item) => item.shader === items[0].shader && item.source === items[0].source),
    "A screensaver is one shader");
  return items;
}

// Lets go of the files of this listing's versions that were turned down or
// replaced. The first statement answers with their digests, for `drop`.
const letGo = (ctx, id) => [
  ctx.db.prepare(`DELETE FROM listing_blobs WHERE listing_id = ? AND version IN (
    SELECT version FROM listing_versions WHERE listing_id = ? AND state IN ('rejected', 'replaced')) RETURNING sha256`).bind(id, id),
  ctx.db.prepare(`UPDATE listing_versions SET poster = NULL, poster_width = NULL, poster_height = NULL
    WHERE listing_id = ? AND state IN ('rejected', 'replaced') AND poster IS NOT NULL`).bind(id),
];

// Deletes those of these files that nothing names any more.
async function drop(ctx, digests) {
  if (!digests.length) return;
  const { results } = await ctx.db.prepare(`DELETE FROM blobs WHERE sha256 IN (SELECT value FROM json_each(?))
    AND NOT EXISTS (SELECT 1 FROM listing_blobs b WHERE b.sha256 = blobs.sha256)
    AND NOT EXISTS (SELECT 1 FROM revision_blobs b WHERE b.sha256 = blobs.sha256) RETURNING sha256`).bind(JSON.stringify(digests)).all();
  if (!results.length) return;
  const files = await Promise.all(results.map(async ({ sha256: digest }) => {
    const file = await ctx.env.MEDIA.get(digest);
    return file && { digest, bytes: new Uint8Array(await file.arrayBuffer()) };
  }));
  await ctx.env.MEDIA.delete(results.map((row) => row.sha256));
  // A submission may have named one of them again between its row going and its
  // bytes going, and found the bytes still there.
  const { results: back } = await ctx.db.prepare("SELECT sha256 FROM blobs WHERE sha256 IN (SELECT value FROM json_each(?))")
    .bind(JSON.stringify(results.map((row) => row.sha256))).all();
  await store(ctx.env, files.filter((file) => file && back.some((row) => row.sha256 === file.digest)));
}

async function submit(ctx, request, account) {
  check(account.handle, "Choose a handle first", 409);
  check(!account.blocked, "This account cannot publish", 403);
  const input = await requestJSON(request);
  check(object(input, ["kind", "slug", "title", "summary", "license", "items", "poster", "uploads"]), "Invalid submission");
  const { kind, slug, title, summary, license = null, poster = null, uploads = {} } = input;
  check(["collection", "screensaver"].includes(kind), "Unknown kind");
  check(typeof slug === "string" && SLUG.test(slug), "A link name is 2 to 40 lowercase letters, digits and hyphens");
  check(plain(title, 80), "Title must be 1 to 80 bytes of plain text");
  check(summary === "" || plain(summary, 160), "Summary must be 160 bytes or less of plain text");
  check(poster === null || (typeof poster === "string" && DIGEST.test(poster)), "Invalid poster digest");
  check(object(uploads), "Invalid uploads");
  const items = readItems(kind, input.items);
  // A list of what the app ships has nothing in it to license.
  check(license === null ? items.every((item) => !item.source) : isSPDX(license), "Invalid SPDX license");
  const id = `${kind}/${account.handle}/${slug}`;
  const other = kind === "collection" ? "screensaver" : "collection";

  const digests = [...new Set([...items.map((item) => item.source), poster].filter(Boolean))];
  check(Object.keys(uploads).every((digest) => digests.includes(digest)), "Unexpected upload");
  const list = JSON.stringify(digests);
  const [withdrawn, taken, owned, shipped, [sent], [queued]] = (await ctx.db.batch([
    ctx.db.prepare(`SELECT target FROM revocations WHERE target = ? OR target IN (SELECT 'blob:sha256:' || value FROM json_each(?))`).bind(id, list),
    ctx.db.prepare("SELECT 1 FROM listings WHERE id = ?").bind(`${other}/${account.handle}/${slug}`),
    ctx.db.prepare(`SELECT DISTINCT b.sha256 FROM listing_blobs b JOIN public_listings p ON p.id = b.listing_id AND p.version = b.version
      WHERE b.sha256 IN (SELECT value FROM json_each(?))`).bind(list),
    ctx.db.prepare("SELECT shader, presets FROM catalogue WHERE shader IN (SELECT value FROM json_each(?))")
      .bind(JSON.stringify(items.map((item) => item.shader))),
    ctx.db.prepare(`SELECT COUNT(CASE WHEN v.state = 'pending' AND l.id <> ? THEN 1 END) AS waiting, COUNT(CASE WHEN v.created_at > ? THEN 1 END) AS today
      FROM listing_versions v JOIN listings l ON l.id = v.listing_id WHERE l.account_id = ?`)
      .bind(id, new Date(Date.now() - 86_400_000).toISOString(), account.id),
    ctx.db.prepare(`SELECT COUNT(*) AS n FROM listing_versions
      WHERE state = 'pending' AND listing_id <> ? AND listing_id NOT IN (SELECT target FROM revocations)`).bind(id),
  ])).map(({ results }) => results);
  check(!withdrawn.some((row) => row.target === id), "This listing was withdrawn", 410);
  check(!withdrawn.length, "A file in this submission was withdrawn", 410);
  check(!taken.length, `You already have a ${other} called ${slug}`, 409);
  check(sent.waiting < MAX_WAITING, "Too many submissions are waiting for review", 429);
  check(sent.today < Number(ctx.env.SUBMISSIONS_A_DAY), "Too many submissions today", 429);
  check(queued.n < MAX_QUEUE, "The review queue is full", 429);

  const files = [];
  const approved = new Set(owned.map((row) => row.sha256));
  async function load(digest, label, type) {
    const uploaded = Object.hasOwn(uploads, digest);
    check(uploaded || approved.has(digest), `Missing upload for ${label}`);
    const bytes = uploaded ? await decodeUpload(uploads[digest], digest, label)
      : new Uint8Array(await (await ctx.env.MEDIA.get(digest)).arrayBuffer());
    files.push({ digest, bytes, type, uploaded });
    return bytes;
  }
  const presets = new Map(shipped.map((row) => [row.shader, new Set(JSON.parse(row.presets))]));
  const bySource = new Map();
  for (const { shader, preset, source } of items) {
    if (source && !bySource.has(source)) bySource.set(source, presetNames(metalSource(await load(source, shader, SOURCE_TYPE))));
    const known = source ? bySource.get(source) : presets.get(shader);
    check(known, `There is no built-in screensaver called ${shader}`, 422);
    check(preset === null || preset === "*" || known.has(preset), `${shader} has no preset called ${preset}`, 422);
  }
  const size = poster && posterSize(await load(poster, "the poster", "image/jpeg"));

  const uploaded = files.filter((file) => file.uploaded);
  await store(ctx.env, uploaded);
  const stored = JSON.stringify(files.map(({ digest, bytes, type }) => ({ digest, size: bytes.length, type })));
  const [, { results: loose }] = await ctx.db.batch([
    ctx.db.prepare("UPDATE listing_versions SET state = 'replaced' WHERE listing_id = ? AND state = 'pending'").bind(id),
    ...letGo(ctx, id),
    ctx.db.prepare(`INSERT INTO blobs (sha256, size) SELECT value ->> 'digest', value ->> 'size' FROM json_each(?) WHERE true
      ON CONFLICT(sha256) DO NOTHING`).bind(stored),
    ctx.db.prepare("INSERT INTO listings (id, kind, owner, slug, account_id) VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING")
      .bind(id, kind, account.handle, slug, account.id),
    ctx.db.prepare(`INSERT INTO listing_versions
        (listing_id, version, state, title, summary, license, items, poster, poster_width, poster_height, created_at)
      SELECT ?, COALESCE(MAX(version), 0) + 1, 'pending', ?, ?, ?, ?, ?, ?, ?, ? FROM listing_versions WHERE listing_id = ?`)
      .bind(id, title, summary, license, JSON.stringify(items), poster, size?.width ?? null, size?.height ?? null,
        new Date().toISOString(), id),
    ctx.db.prepare(`INSERT INTO listing_blobs (listing_id, version, sha256, content_type)
      SELECT ?, (SELECT MAX(version) FROM listing_versions WHERE listing_id = ?), value ->> 'digest', value ->> 'type'
      FROM json_each(?)`).bind(id, id, stored),
  ]);
  await store(ctx.env, uploaded);
  await drop(ctx, loose.map((row) => row.sha256));
  return json({ id, state: "pending" }, 202);
}

async function ownListings(ctx, account) {
  const { results } = await ctx.db.prepare(`SELECT l.id, v.title, v.state, v.reason, EXISTS (
      SELECT 1 FROM withdrawn_versions w WHERE w.listing_id = v.listing_id AND w.version = v.version) AS withdrawn,
      EXISTS (SELECT 1 FROM public_listings p WHERE p.id = l.id) AS live
    FROM listings l JOIN listing_versions v ON v.listing_id = l.id
      AND v.version = (SELECT MAX(version) FROM listing_versions WHERE listing_id = l.id)
    WHERE l.account_id = ? ORDER BY v.created_at DESC, l.id`).bind(account.id).all();
  return json({ listings: results.map(({ id, title, state, reason, withdrawn, live }) =>
    ({ id, title, ...(withdrawn ? { state: "rejected", reason: "Withdrawn" } : { state, reason }), live: live === 1 })) });
}

// `target` names the version as well as the listing, so an update sent while
// the reviewer is reading cannot be approved unread.
const WAITING = `FROM listing_versions v JOIN listings l ON l.id = v.listing_id
  WHERE v.state = 'pending' AND l.id NOT IN (SELECT target FROM revocations)`;

async function queue(ctx, query) {
  if (query.has("target")) return json(await submission(ctx, query.get("target")));
  const owner = query.get("owner"), cursor = query.get("cursor");
  const mine = owner ? " AND l.owner = ?" : "", from = owner ? [owner] : [];
  const [{ results }, { results: [{ waiting }] }] = await ctx.db.batch([
    ctx.db.prepare(`SELECT v.listing_id, v.version, v.title, v.created_at, l.version AS live, json_array_length(v.items) AS items,
        (SELECT COUNT(DISTINCT value ->> 'source') FROM json_each(v.items)) AS sources
      ${WAITING}${mine} ${cursor ? "AND (v.created_at, v.listing_id) > (?, ?)" : ""}
      ORDER BY v.created_at, v.listing_id LIMIT ${QUEUE_PAGE + 1}`).bind(...from, ...(cursor ? readCursor("queue", cursor) : [])),
    ctx.db.prepare(`SELECT COUNT(*) AS waiting ${WAITING}${mine}`).bind(...from),
  ]);
  const rows = results.slice(0, QUEUE_PAGE);
  return json({ waiting, next: results.length > QUEUE_PAGE ? writeCursor("queue", rows.at(-1)) : null,
    queue: rows.map((row) => ({ target: `${row.listing_id}@${row.version}`, id: row.listing_id, live: row.live || null,
      title: row.title, items: row.items, sources: row.sources, submittedAt: row.created_at })) });
}

const readTarget = (target) => {
  const [, id, version] = String(target).match(/^(.+)@([1-9]\d{0,8})$/) ?? [];
  return isListing(id) ? [id, Number(version)] : null;
};

async function submission(ctx, target) {
  const which = readTarget(target);
  check(which, "Name the version too, as in collection/ada/neon-nights@2");
  const row = await ctx.db.prepare(`SELECT v.*, l.kind, l.owner, l.slug, l.version AS live
    ${WAITING} AND v.listing_id = ? AND v.version = ?`).bind(...which).first();
  check(row, `${target} is not waiting`, 404);
  const items = JSON.parse(row.items);
  return { target, id: row.listing_id, kind: row.kind, owner: row.owner, slug: row.slug, version: row.version, live: row.live || null,
    title: row.title, summary: row.summary, license: row.license, items, sources: [...new Set(items.map((item) => item.source).filter(Boolean))],
    poster: row.poster, cover: coverOf(row, await shipped(ctx, [row])), submittedAt: row.created_at };
}

async function review(ctx, request) {
  const data = await requestJSON(request, 2 * 1024 * 1024);
  const which = readTarget(data?.target);
  check(object(data, ["target", "decision", "reason", "card"]) && which && ["approve", "reject"].includes(data.decision), "Invalid review");
  check(data.reason === undefined ? data.decision === "approve" : plain(data.reason, 1200), "A rejection needs a reason");
  const approve = data.decision === "approve", now = new Date().toISOString();
  const [id, version] = which, batch = [];
  let card = null;
  if (approve && data.card !== undefined) {
    const bytes = decodeBase64(data.card, "the card");
    const size = jpegSize(bytes);
    check(size?.width === 1200 && size.height === 630 && bytes.length <= 1024 * 1024, "Card must be a 1200 by 630 JPEG of 1 MiB or less");
    card = await sha256(bytes);
    await ctx.env.MEDIA.put(card, bytes, { onlyIf: { etagDoesNotMatch: "*" } });
    batch.push(ctx.db.prepare("INSERT INTO blobs (sha256, size) VALUES (?, ?) ON CONFLICT(sha256) DO NOTHING").bind(card, bytes.length));
  }
  batch.push(ctx.db.prepare(`UPDATE listing_versions SET state = ?, reason = ?, card = ?, reviewed_at = ?
    WHERE listing_id = ? AND version = ? AND state = 'pending' AND (? = 0 OR NOT EXISTS (
      SELECT 1 FROM withdrawn_versions w WHERE w.listing_id = listing_versions.listing_id AND w.version = listing_versions.version))
    RETURNING version`).bind(approve ? "approved" : "rejected", data.reason ?? null, card, now, ...which, Number(approve)));
  const decided = batch.length - 1;
  // Both read the row the statement above decided, and match nothing if it
  // decided nothing.
  if (approve) batch.push(
    ctx.db.prepare(`UPDATE listings SET version = v.version, approved_at = COALESCE(approved_at, v.reviewed_at), updated_at = v.reviewed_at
      FROM listing_versions v WHERE v.listing_id = listings.id AND v.state = 'approved'
        AND listings.id = ? AND v.version = ?`).bind(...which),
    ctx.db.prepare(`INSERT INTO listing_blobs (listing_id, version, sha256, content_type)
      SELECT listing_id, version, card, 'image/jpeg' FROM listing_versions
      WHERE listing_id = ? AND version = ? AND state = 'approved' AND card = ? ON CONFLICT DO NOTHING`).bind(...which, card));
  else batch.push(...letGo(ctx, id));
  const results = await ctx.db.batch(batch);
  if (!results[decided].results.length) {
    if (card) await drop(ctx, [card]);
    const row = await ctx.db.prepare("SELECT state FROM listing_versions WHERE listing_id = ? AND version = ?").bind(...which).first();
    check(row, "Submission not found", 404);
    check(row.state !== "pending", "A file in this submission was withdrawn", 410);
    throw new HTTPError(409, `This submission is already ${row.state}`);
  }
  if (!approve) await drop(ctx, results[decided + 1].results.map((row) => row.sha256));
  return json({ id, version, state: approve ? "approved" : "rejected" });
}

// What is waiting from them is turned down one by one, like anything else.
async function block(ctx, request) {
  const data = await requestJSON(request, 1024);
  check(object(data, ["handle", "blocked"]) && typeof data.handle === "string" && typeof data.blocked === "boolean", "Invalid block");
  const row = await ctx.db.prepare("UPDATE accounts SET blocked = ? WHERE handle = ? RETURNING handle").bind(Number(data.blocked), data.handle).first();
  check(row, "Nobody has that handle", 404);
  return json({ handle: row.handle, blocked: data.blocked });
}

async function adminBlob(ctx, digest) {
  const row = await ctx.db.prepare("SELECT content_type FROM listing_blobs WHERE sha256 = ? LIMIT 1").bind(digest).first();
  const file = row && await ctx.env.MEDIA.get(digest);
  check(file, "Blob not found", 404);
  const h = headers({ privateLink: true });
  h.set("Content-Type", row.content_type);
  h.set("Content-Disposition", "attachment");
  return new Response(file.body, { headers: h });
}

async function reports(ctx) {
  const { results } = await ctx.db.prepare(`SELECT id, target, reason, created_at AS createdAt FROM reports
    WHERE state = 'new' ORDER BY created_at, id`).all();
  return json({ reports: results });
}
async function resolveReport(ctx, request) {
  const data = await requestJSON(request, 1024);
  check(object(data, ["id"]) && typeof data.id === "string", "Expected a report id");
  const row = await ctx.db.prepare("UPDATE reports SET state = 'resolved' WHERE id = ? AND state = 'new' RETURNING id").bind(data.id).first();
  check(row, "Report not found", 404);
  return json({ resolved: row.id });
}

/// The Response for one of this file's routes, or undefined when it is not one.
export async function listingRoutes(ctx, request, url) {
  const path = url.pathname, method = request.method === "HEAD" ? "GET" : request.method;
  const route = `${method} ${path}`;
  const { env } = ctx;
  if (path.startsWith("/api/v1/admin/") && path !== "/api/v1/admin/revocations") {
    check(await isAdmin(request, env), "Administrator required", 401);
    if (route === "GET /api/v1/admin/queue") return queue(ctx, url.searchParams);
    if (route === "POST /api/v1/admin/reviews") return review(ctx, request);
    if (route === "POST /api/v1/admin/blocks") return block(ctx, request);
    if (route === "GET /api/v1/admin/reports") return reports(ctx);
    if (route === "POST /api/v1/admin/reports") return resolveReport(ctx, request);
    const blob = method === "GET" && path.match(ADMIN_BLOB);
    return blob ? adminBlob(ctx, blob[1]) : undefined;
  }
  if (route === "POST /api/v1/accounts") return createAccount(ctx, request);
  if (route === "POST /api/v1/listings/counts") return countsFor(ctx, request);
  if (route === "GET /api/v1/listings") {
    const query = url.searchParams;
    const { rows, next } = await browse(ctx, { kind: query.get("kind"), sort: query.get("sort") || "top", q: query.get("q") ?? "", cursor: query.get("cursor") });
    return json({ listings: rows.map(listing), next });
  }
  const one = method === "GET" && path.match(LISTING_ROUTE);
  if (one) return json(listing(await requireListing(ctx, one[1])));

  const opinion = method === "PUT" && path.match(OPINION_ROUTE);
  const install = method === "POST" && path.match(INSTALL_ROUTE);
  const mine = ["GET /api/v1/me", "PUT /api/v1/me", "GET /api/v1/me/listings", "POST /api/v1/listings"].includes(route);
  if (!opinion && !install && !mine) return undefined;
  const account = await accountFor(ctx.db, request);
  check(account, "Account required", 401);
  if (route === "GET /api/v1/me") return json({ handle: account.handle });
  if (route === "GET /api/v1/me/listings") return ownListings(ctx, account);
  if (route === "POST /api/v1/listings") {
    await rate(env.PUBLISH_LIMIT, account.id);
    return submit(ctx, request, account);
  }
  await rate(env.OPINION_LIMIT, account.id);
  if (opinion) return setOpinion(ctx, request, account, opinion[1]);
  if (install) return countInstall(ctx, account, install[1]);
  return claimHandle(ctx, request, account);
}
