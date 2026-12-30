import { blobPath, browse, coverOf, findListing, pagePath, shipped } from "./listings.js";
import { ORIGIN, escapeHTML as e, headers, site } from "./postcards.js";

// The pages people share. They work with no script: the poster, what is in the
// set, and one button that opens it on the Mac.

const PAGE = /^\/([cs])\/([a-z0-9-]{2,40})\/([a-z0-9-]{2,40})$/;
const DOWNLOAD = "https://github.com/codyhxyz/lerping-at-home/releases/latest";
const SHOWCASE = { path: "/images/social.jpg", width: 1200, height: 630, alt: "Six Lerping@Home screensavers side by side" };
const ABOUT = `<section class="about"><h2>What a collection is</h2>
<p>A collection is a set of screensavers that belong together. Install one, and everything in it joins the rotation your Mac plays when it is idle. Remove it, and the rest stay as they were. Install it again, and the choices you made in it come back.</p>
<p>The built-in collections come with Lerping@Home. Community collections are made by people who use the app. Anyone can publish one from LerpPlayground, with a poster and a short description, under a handle they choose. It takes no email address. A person checks each submission before it is listed, because a screensaver is code that runs on your Mac.</p>
<p>Open a collection here to see what is in it. The button on its page opens it in the app, where you can look through it before you install it. People who have the app can like a collection or keep it as a favorite, and the best liked come first.</p></section>`;

const CSS = `
  .masthead nav { display:flex; gap:1.2rem }
  .share { display:grid; grid-template-columns:minmax(0,5fr) minmax(0,7fr); gap:clamp(1.5rem,5vw,5rem); align-items:start }
  .share h1 { font-size:clamp(2.3rem,5vw,4.55rem) }
  .share .poster { max-height:82vh; width:auto; max-width:100%; margin-inline:auto }
  .poster { display:block; width:100%; aspect-ratio:2 / 3; object-fit:cover; background:#dfded4 }
  .blank { display:grid; place-items:center; padding:1rem; text-align:center; font:1.9rem/1.1 var(--serif); overflow-wrap:anywhere }
  .tags { row-gap:.55rem }
  .tags li { text-transform:none }
  .posters { display:grid; grid-template-columns:repeat(auto-fill,minmax(min(100%,190px),1fr)); gap:1.6rem 1.3rem; padding:0; margin:0; list-style:none }
  .posters figure { margin:0 }
  .posters figcaption { display:block }
  .posters strong { display:block; color:var(--ink) }
  .posters a { text-decoration:none }
  .posters a:hover strong { text-decoration:underline; text-underline-offset:.25em }
  section.shelf { margin-top:clamp(2rem,5vw,4rem) }
  form input[type=text] { font:inherit; width:100%; padding:.48rem .8rem; border:1px solid var(--line); background:var(--white) }
  form label { display:block; margin-block:.6rem }
  @media (max-width:720px) { .share { grid-template-columns:1fr } .share .poster { max-height:58vh } }`;

async function render(env, { title, description, path, picture = SHOWCASE, main, status = 200, listed = true }) {
  // The front page owns the look; a second copy of its colors here would drift.
  const front = await site(env, "/index.html");
  const style = (await front.text()).match(/<style>([\s\S]*?)<\/style>/)[1];
  const h = headers({ privateLink: !listed });
  h.set("Content-Type", "text/html; charset=utf-8");
  h.set("Content-Security-Policy", "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
  // With no-referrer a browser posts this page's own form as Origin: null.
  h.set("Referrer-Policy", "same-origin");
  const url = ORIGIN + path, image = ORIGIN + picture.path;
  const tags = listed ? `
<meta name="description" content="${e(description)}">
<link rel="canonical" href="${e(url)}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Lerping@Home">
<meta property="og:title" content="${e(title)}">
<meta property="og:description" content="${e(description)}">
<meta property="og:url" content="${e(url)}">
<meta property="og:image" content="${e(image)}">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="${picture.width}">
<meta property="og:image:height" content="${picture.height}">
<meta property="og:image:alt" content="${e(picture.alt)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="${e(title)}">
<meta name="twitter:description" content="${e(description)}">
<meta name="twitter:image" content="${e(image)}">` : `
<meta name="robots" content="noindex, nofollow">`;
  return new Response(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${e(title)} — Lerping@Home</title>${tags}
<style>${style}${CSS}
</style>
</head>
<body>
<header class="masthead"><div class="wrap"><a class="wordmark" href="/">Lerping@Home</a><nav><a href="/collections">Collections</a></nav></div></header>
<main class="wrap">${main}</main>
<footer><div class="wrap"><span>Works for idle screens.</span><a href="${DOWNLOAD}">Lerping for Mac</a><a href="https://github.com/codyhxyz/lerping-at-home">Source &amp; credits</a></div></footer>
</body>
</html>`, { status, headers: h });
}

const by = (row) => row.built_in ? "Lerping@Home" : row.owner;
const works = (row) => Map.groupBy(JSON.parse(row.items), (item) => `${item.shader} ${item.source ?? ""}`);
function blurb(row) {
  const count = works(row).size;
  const fact = `${row.kind === "screensaver" ? "A screensaver" : count === 1 ? "1 screensaver" : `${count} screensavers`} for Mac by ${by(row)}.`;
  return row.summary ? `${row.summary.replace(/([^.!?…])$/u, "$1.")} ${fact}` : fact;
}

const poster = (digest, alt, lazy) => `<img class="poster" src="${blobPath(digest)}" alt="${e(alt)}"${lazy ? ' loading="lazy"' : ""}>`;
const tile = ({ image, title, note, href }) =>
  `<li><a href="${e(href)}"><figure>${image}<figcaption><strong>${e(title)}</strong>${e(note)}</figcaption></figure></a></li>`;

// What a collection holds, one entry to a screensaver. Only shipped ones have a
// public picture; the rest are named.
function contents(row, catalogue) {
  const tiles = [], names = [];
  for (const items of works(row).values()) {
    const [{ title, shader, preset, source }] = items;
    const known = source ? null : catalogue.get(shader);
    const name = known?.title ?? (preset && title.endsWith(` · ${preset}`) ? title.slice(0, -` · ${preset}`.length) : title);
    const note = items.map((item) => item.preset).filter((look) => look && look !== "*").join(", ");
    if (known?.poster) tiles.push(tile({ image: poster(known.poster, name, true), title: name, note, href: pagePath(known) }));
    else names.push(`<li>${known ? `<a href="${e(pagePath(known))}">${e(name)}</a>` : e(name)}</li>`);
  }
  return `<section class="shelf">${tiles.length ? `<ul class="posters">${tiles.join("\n")}</ul>` : ""}${
    names.length ? `<ul class="tags" aria-label="Screensavers">${names.join("")}</ul>` : ""}</section>`;
}

function looks(row, catalogue) {
  const items = JSON.parse(row.items);
  const names = items.some((item) => item.preset === "*") && !items[0].source
    ? JSON.parse(catalogue.get(items[0].shader)?.presets ?? "[]") : items.map((item) => item.preset).filter((name) => name && name !== "*");
  return names.length ? `<ul class="tags" aria-label="Looks">${names.map((name) => `<li>${e(name)}</li>`).join("")}</ul>` : "";
}

async function listingPage(ctx, row) {
  const catalogue = await shipped(ctx, [row]);
  const cover = coverOf(row, catalogue);
  const shelf = row.kind === "screensaver" && row.built_in ? catalogue.get(JSON.parse(row.items)[0].shader) : null;
  const back = shelf?.shelf_slug ? { href: pagePath({ kind: shelf.shelf_kind, owner: shelf.shelf_owner, slug: shelf.shelf_slug }), title: shelf.shelf_title }
    : { href: "/collections", title: "Collections" };
  const totals = [["like", row.likes], ["favorite", row.favorites], ["install", row.installs]]
    .filter(([, n]) => n).map(([word, n]) => `${n} ${word}${n === 1 ? "" : "s"}`).join(" · ");
  const alt = `Poster for ${row.title}`;
  const main = `<nav class="breadcrumb"><a href="${e(back.href)}">← ${e(back.title)}</a></nav>
<article${cover ? ` class="share"><div>${poster(cover, alt)}</div>` : ">"}<div class="placard">
<p class="label">${row.kind === "collection" ? "Collection" : "Screensaver"}</p><h1>${e(row.title)}</h1><p>By ${e(by(row))}</p>
${row.summary ? `<p>${e(row.summary)}</p>` : ""}${row.kind === "screensaver" ? looks(row, catalogue) : ""}${totals ? `<p class="muted">${totals}</p>` : ""}
<div class="actions"><a class="button primary" href="lerp://${e(row.id)}">Open in Lerping</a> <a href="${DOWNLOAD}">Download for Mac</a></div>
${row.license ? `<p class="secondary">License: ${e(row.license)}</p>` : ""}${row.built_in ? "" : `<details class="secondary"><summary>Report</summary>
<form method="post" action="/api/v1/reports"><input type="hidden" name="target" value="${e(row.id)}">
<label>What is wrong? <input type="text" name="reason" required maxlength="1000"></label><button>Send</button></form></details>`}
</div></article>${row.kind === "collection" ? contents(row, catalogue) : ""}`;
  // Unfurlers crop to a landscape frame and would take the middle out of a
  // portrait poster, so they get the card made from it when it was reviewed.
  const picture = row.card ? { path: blobPath(row.card), width: 1200, height: 630, alt }
    : row.poster ? { path: blobPath(row.poster), width: row.poster_width, height: row.poster_height, alt } : SHOWCASE;
  return render(ctx.env, { title: row.title, description: blurb(row), path: pagePath(row), picture, main });
}

async function collectionsPage(ctx, cursor) {
  const { rows, next } = await browse(ctx, { kind: "collection", sort: "top", q: "", cursor });
  const { results: ours } = cursor ? { results: [] } : await ctx.db.prepare(`SELECT * FROM public_listings
    WHERE built_in = 1 AND kind = 'collection' ORDER BY position`).all();
  const catalogue = await shipped(ctx, [...ours, ...rows]);
  const entry = (row) => {
    const cover = coverOf(row, catalogue);
    return tile({ image: cover ? poster(cover, `Poster for ${row.title}`, true) : `<div class="poster blank" aria-hidden="true">${e(row.title)}</div>`,
      title: row.title, note: row.summary, href: pagePath(row) });
  };
  const shelf = (title, entries) => entries.length ? `<section class="shelf"><div class="shelf-header"><h2>${title}</h2></div><ul class="posters">${
    entries.map(entry).join("\n")}</ul></section>` : "";
  return render(ctx.env, {
    title: "Screensaver collections", description: "Sets of screensavers for Mac, drawn live on the GPU: fractals, simulations, 3D captures, gradients and more.",
    path: "/collections", listed: !cursor,
    main: `<h1>Collections</h1><p>Sets of screensavers for Mac, drawn live on the GPU.</p>${shelf("Built in", ours)}${shelf("Community", rows)}${cursor ? "" : ABOUT}${
      next ? `<p><a class="button" href="/collections?cursor=${encodeURIComponent(next)}">More</a></p>` : ""}`,
  });
}

function unavailable(env, status) {
  return render(env, { status, listed: false, title: status === 410 ? "Withdrawn" : "Not found",
    main: `<nav class="breadcrumb"><a href="/collections">← Collections</a></nav><h1>${status === 410 ? "Withdrawn" : "Not found"}</h1>` });
}
export function reportReceived(ctx) {
  return render(ctx.env, { status: 202, listed: false, title: "Report sent",
    main: `<nav class="breadcrumb"><a href="/collections">← Collections</a></nav><h1>Report sent</h1>` });
}

function plainText(body, type) {
  const h = headers();
  h.set("Content-Type", `${type}; charset=utf-8`);
  return new Response(body, { headers: h });
}
async function sitemap(ctx) {
  const { results } = await ctx.db.prepare(`SELECT kind, owner, slug, updated_at FROM public_listings
    ORDER BY built_in DESC, approved_at, id LIMIT 49000`).all();
  const pages = [{ path: "/" }, { path: "/collections" }, ...results.map((row) => ({ path: pagePath(row), changed: row.updated_at.slice(0, 10) }))];
  return plainText(`<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${pages.map(({ path, changed }) => `<url><loc>${e(ORIGIN + path)}</loc>${changed ? `<lastmod>${changed}</lastmod>` : ""}</url>`).join("\n")}
</urlset>
`, "application/xml");
}

/// The Response for one of these pages, or undefined when it is not one.
export async function listingPages(ctx, url) {
  if (url.pathname === "/collections") return collectionsPage(ctx, url.searchParams.get("cursor"));
  // Pictures live under /api/, and a link preview obeys robots.txt.
  if (url.pathname === "/robots.txt") return plainText(`User-agent: *\nAllow: /\n\nSitemap: ${ORIGIN}/sitemap.xml\n`, "text/plain");
  if (url.pathname === "/sitemap.xml") return sitemap(ctx);
  if (!/^\/[cs]\//.test(url.pathname)) return undefined;
  const [, letter, owner, slug] = url.pathname.match(PAGE) ?? [];
  if (!letter) return unavailable(ctx.env, 404);
  const { status, row } = await findListing(ctx, `${letter === "c" ? "collection" : "screensaver"}/${owner}/${slug}`);
  return row ? listingPage(ctx, row) : unavailable(ctx.env, status);
}
