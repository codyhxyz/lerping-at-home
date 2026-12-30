import { reference } from "./records.js";
// The eight shipped pieces that had a share link before collections existed.
import STOCK from "./stock.json" with { type: "json" };

export const ORIGIN = "https://lerping.codyh.xyz";

const freshHeaders = {
  "Cache-Control": "no-store",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "no-referrer",
};
export function headers({ privateLink = false, cors = false } = {}) {
  const h = new Headers(freshHeaders);
  if (privateLink) h.set("X-Robots-Tag", "noindex, nofollow");
  if (cors) h.set("Access-Control-Allow-Origin", "*");
  return h;
}
export function json(value, status = 200, options) {
  const h = headers(options);
  h.set("Content-Type", "application/json; charset=utf-8");
  return new Response(JSON.stringify(value), { status, headers: h });
}

async function stockBlocked(db, entry) {
  return Boolean(await db.prepare("SELECT 1 FROM revocations WHERE target IN (?, ?) LIMIT 1")
    .bind(`${entry.record.kind}:sha256:${entry.id}`, entry.record.source || "").first());
}
export async function lookup(ctx, target, { allowStock = true } = {}) {
  // Resolve public state, existence, and withdrawal in the same primary query.
  const row = await ctx.db.prepare(`SELECT a.*, r.canonical_json, s.name, s.bio, s.url,
    p.id IS NOT NULL AS public, w.id IS NOT NULL OR EXISTS(SELECT 1 FROM revocations WHERE target = ?) AS withdrawn
    FROM (SELECT 1) AS anchor
    LEFT JOIN artifacts a ON a.id = ? AND a.kind = ?
    LEFT JOIN revisions r ON r.id = a.id LEFT JOIN artists s ON s.id = a.artist_id
    LEFT JOIN public_artifacts p ON p.id = a.id LEFT JOIN withdrawn_artifacts w ON w.id = a.id`)
    .bind(target.value, target.id, target.kind).first();
  if (row.withdrawn) return { status: 410 };
  if (row.id) return row.public && row.canonical_json ? { status: 200, row } : { status: 404 };
  if (allowStock) {
    const stock = STOCK.find((entry) => entry.id === target.id && entry.record.kind === target.kind);
    if (stock) return await stockBlocked(ctx.db, stock) ? { status: 410 } : { status: 200, stock };
  }
  return { status: 404 };
}

const artist = (row) => ({ name: row.name, bio: row.bio, url: row.url });
const credit = (row) => ({ kind: row.kind, id: row.id, title: row.title, artist: artist(row) });
export async function postcard(ctx, record, result) {
  if (result.stock) return result.stock;
  const { row } = result;
  const { results: credits } = await ctx.db.prepare(`WITH RECURSIVE trail(id, hop) AS (
    SELECT target_id, 1 FROM lineage WHERE artifact_id = ? AND relation = 'remix_of'
    UNION ALL SELECT e.target_id, t.hop + 1 FROM trail t JOIN lineage e ON e.artifact_id = t.id
    WHERE e.relation = 'remix_of' AND t.hop < 16
  ) SELECT a.kind, a.id, a.title, r.canonical_json, s.name, s.bio, s.url FROM trail t
    JOIN public_artifacts a ON a.id = t.id JOIN artists s ON s.id = a.artist_id JOIN revisions r ON r.id = a.id ORDER BY t.hop`)
    .bind(row.id).all();
  const media = await ctx.db.prepare(`WITH RECURSIVE artwork(id, branch, hop) AS (
    SELECT ?, '', 0
    UNION ALL SELECT e.target_id, artwork.branch || '/' || printf('%03d', e.position), hop + 1
    FROM artwork JOIN lineage e ON e.artifact_id = artwork.id WHERE hop < 16 AND
      (e.relation = 'remix_of' OR NOT EXISTS (SELECT 1 FROM lineage r WHERE r.artifact_id = artwork.id AND r.relation = 'remix_of'))
  ) SELECT s.sha256 AS still, v.sha256 AS video, v.content_type AS video_type, a.tags
    FROM artwork JOIN public_artifacts a ON a.id = artwork.id
    JOIN revision_blobs s ON s.artifact_id = artwork.id AND s.role = 'still'
    LEFT JOIN revision_blobs v ON v.artifact_id = artwork.id AND v.role = 'video'
    ORDER BY branch LIMIT 1`).bind(row.id).first();
  let members;
  if (record.kind === "playlist") {
    const ordered = await ctx.db.prepare(`SELECT a.kind, a.id, a.title, s.name, s.bio, s.url FROM lineage l
      JOIN public_artifacts a ON a.id = l.target_id JOIN artists s ON s.id = a.artist_id
      WHERE l.artifact_id = ? AND l.relation = 'contains' ORDER BY l.position`).bind(row.id).all();
    members = ordered.results.map(credit);
  }
  return {
    ...credit(row), record, description: row.description,
    tags: { ...JSON.parse(media?.tags || "{}"), ...JSON.parse(row.tags) }, lineage: credits.map(credit), members,
    license: record.license || credits.map((c) => JSON.parse(c.canonical_json).license).find(Boolean),
    still: media?.still ? `/api/v1/blobs/${media.still}` : null,
    video: media?.video ? { url: `/api/v1/blobs/${media.video}`, type: media.video_type } : null,
  };
}

export const escapeHTML = (text) => String(text ?? "").replace(/[&<>"']/g, (c) =>
  ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
export function artifactResponse(record, canonical, privateLink) {
  const h = headers({ privateLink, cors: true });
  h.set("Content-Type", "application/json; charset=utf-8");
  return new Response(canonical ?? JSON.stringify(record), { headers: h });
}

export function stockTarget(kind, id) { return reference(`${kind}:sha256:${id}`); }
