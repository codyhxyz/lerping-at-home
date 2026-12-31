import { blobPath, browse, byOwner, coverOf, findListing, pagePath, searchShipped, shipped } from "./listings.js";
import { ORIGIN, escapeHTML as e, headers } from "./postcards.js";
import CLIPS from "./clips.json" with { type: "json" };
import PLAY from "./play.json" with { type: "json" };
import HOVER from "./hover.json" with { type: "json" };
import ABOUT from "./about.json" with { type: "json" };

// The pages people share. They work with no script: the poster, what is in the
// set, and one button that opens it on the Mac.

const AUTHOR = /^\/by\/([a-z0-9-]{2,40})$/;
const PAGE = /^\/([cs])\/([a-z0-9-]{2,40})\/([a-z0-9-]{2,40})$/;
const SOURCE = "https://github.com/codyhxyz/lerping-at-home";
const SHOWCASE = { path: "/images/social.jpg", width: 1200, height: 630, alt: "Six Lerping@Home screensavers side by side" };
const TIERS = [["recommended", "Recommended"], ["extra", "Extras"]];

// Posters are the color here. Everything else is what the Mac itself looks
// like with the lights off: its own typeface, set wide, on black.
const CSS = `
  :root { color-scheme:dark; --dim:#a1a1a6; --edge:#ffffff24; --gutter:clamp(1.1rem,3.4vw,3rem) }
  * { box-sizing:border-box }
  body { margin:0; color:#fff; background:#000; font:1.0625rem/1.5 system-ui,-apple-system,sans-serif; -webkit-font-smoothing:antialiased }
  h1, h2 { margin:0; font-weight:700; font-variation-settings:"wdth" 130; line-height:1.04; letter-spacing:-.018em; text-wrap:balance; overflow-wrap:anywhere }
  h1 { font-size:clamp(2.1rem,5.2vw,4.6rem) }
  h2 { font-size:clamp(1.5rem,2.6vw,2.3rem) }
  h3 { margin:0; font-size:1.0625rem; font-weight:600 }
  p { margin:0; max-width:34rem; text-wrap:pretty }
  a { color:inherit; text-underline-offset:.2em; text-decoration-color:#ffffff66 }
  a:hover { text-decoration-color:currentColor }
  ul { margin:0; padding:0; list-style:none }
  :focus-visible { outline:3px solid #fff; outline-offset:3px; border-radius:4px }
  .dim { color:var(--dim) }
  .button, button { display:inline-block; padding:.5rem 1.05rem; border:0; border-radius:8px; color:#fff; background:#ffffff2e; font:inherit; font-weight:600; text-decoration:none; cursor:pointer }
  .button:hover, button:hover { background:#ffffff47 }
  .primary { color:#000; background:#fff }
  .primary:hover { background:#dcdce0 }
  .masthead { position:relative; z-index:2; display:flex; flex-wrap:wrap; justify-content:space-between; gap:.4rem 1rem; padding:1.1rem var(--gutter) }
  .masthead a { font-weight:600; text-decoration:none }
  .masthead nav { display:flex; gap:clamp(.8rem,3vw,1.6rem) }
  main { padding:clamp(1.5rem,4vw,3.5rem) var(--gutter) clamp(4rem,9vw,8rem) }
  main > * + * { margin-top:clamp(3rem,7vw,6rem) }
  footer { display:flex; flex-wrap:wrap; gap:.4rem 1.6rem; padding:1.6rem var(--gutter); color:var(--dim); font-size:.9375rem }

  .poster { display:block; width:100%; aspect-ratio:2 / 3; object-fit:cover; border-radius:10px; outline:1px solid var(--edge); outline-offset:-1px; background:#1c1c1e }
  .blank { display:grid; align-content:end; padding:.8em; color:var(--dim); line-height:1.3 }
  .art { position:relative; display:block }
  .art video { position:absolute; inset:0; width:100%; height:100%; object-fit:cover; border-radius:10px; outline:1px solid var(--edge); outline-offset:-1px; opacity:0; transition:opacity .25s }
  .art video.on { opacity:1 }
  .needs { position:absolute; top:.45rem; right:.45rem; display:grid; place-items:center; width:1.7rem; height:1.7rem; border-radius:50%; color:#fff; background:#000000b3 }
  .needs svg { width:1.05rem; height:1.05rem; fill:none; stroke:currentColor; stroke-width:1.7; stroke-linecap:round; stroke-linejoin:round }
  .needs span { position:absolute; top:calc(100% + .3rem); right:0; padding:.12rem .5rem; border-radius:6px; background:#000000d9; font-size:.8125rem; font-weight:400; line-height:1.4; white-space:nowrap; opacity:0; pointer-events:none }
  .needs:hover span, .needs:focus-visible span, a:focus-visible .needs span { opacity:1 }
  .posters { display:grid; grid-template-columns:repeat(auto-fill,minmax(min(44%,var(--card,190px)),1fr)); gap:1.8rem 1.2rem }
  .posters a, .strip a { display:block; text-decoration:none }
  .posters strong, .strip strong { display:block; margin-top:.55rem; font-weight:600; line-height:1.3 }
  .posters a:hover strong { text-decoration:underline }
  .posters .note { color:var(--dim); font-size:.9375rem }
  section h2 + * { margin-top:1.3rem }
  .posters + .names { margin-top:1.6rem }
  .about > p + p { margin-top:.9rem }

  .share { display:grid; grid-template-columns:minmax(0,5fr) minmax(0,7fr); gap:clamp(1.5rem,5vw,5rem); align-items:end }
  .share .art { width:fit-content; margin-left:auto }
  .share .poster { width:auto; max-width:100%; max-height:76vh }
  .facts > * + * { margin-top:1rem }
  .facts h1 + p { margin-top:.5rem }
  .actions { display:flex; flex-wrap:wrap; gap:.7rem; margin-top:1.6rem }
  /* The poster gives way, so what the collection holds shows before anyone scrolls. */
  .lead .poster { max-height:max(13rem,100svh - 17.5rem) }
  .lead { grid-template-rows:1fr auto; row-gap:1.6rem }
  .lead > div:first-child { grid-row:1 / 3 }
  .lead > .about { grid-column:2 }
  article:not(.lead) > .about { margin-top:1.6rem }
  .lead + section { margin-top:clamp(1.6rem,3.6vw,2.6rem) }
  .names li { display:inline }
  .names li:not(:last-child)::after { content:", " }
  form { display:grid; gap:.7rem; max-width:24rem; margin-top:.7rem; justify-items:start }
  form label { display:grid; gap:.4rem; width:100% }
  form input[type=text] { font:inherit; padding:.45rem .7rem; border:1px solid var(--edge); border-radius:8px; background:#1c1c1e }
  .names a { display:inline-block }
  .names .needs { position:relative; top:auto; right:auto; display:inline-grid; margin-left:.35rem; vertical-align:-.16em; background:#1c1c1e }
  .needs:hover { z-index:1 }
  @media (max-width:420px) { .masthead { font-size:.9375rem } }
  @media (max-width:720px) { .share { grid-template-columns:1fr } .share .art { margin:0 } .share .poster { max-height:62vh }
    .lead { grid-template-columns:2fr 3fr; gap:1.1rem } .lead h1 { font-size:1.6rem } .lead > div:first-child { grid-row:auto } .lead > .about { grid-column:1 / -1 } }`;

// Rows short enough that the next one starts before the window ends.
const SHELF_CSS = `
  @media (min-width:721px) { main { --card:clamp(9rem,(100svh - 35rem) * .66,15rem) } }
  main > * + * { margin-top:clamp(2rem,3.4vw,3rem) }`;

const SEARCH_CSS = `${SHELF_CSS}
  .lede { margin-top:.9rem }
  .search { display:flex; flex-wrap:wrap; gap:.7rem; max-width:none; margin-top:1.6rem }
  .search input[type=search] { flex:1 1 14rem; max-width:26rem; font:inherit; padding:.45rem .8rem; border:1px solid var(--edge); border-radius:8px; color:inherit; background:#1c1c1e }
  .choice { display:flex; flex-wrap:wrap; gap:.4rem; margin-top:.9rem }
  .choice .button { padding:.2rem .8rem; font-size:.9375rem }
  .found > * + * { margin-top:clamp(2.2rem,5vw,3.6rem) }
  .found h2 a { text-decoration:none } .found h2 a:hover { text-decoration:underline }`;

const HOME_CSS = `
  .stage { position:relative; isolation:isolate; display:flex; flex-direction:column; justify-content:space-between; min-height:calc(100vh - 6rem); min-height:calc(100svh - 6rem); overflow:hidden }
  .stage + main { padding-top:1.6rem }
  .stage video { position:absolute; inset:0; z-index:-3; width:100%; height:100%; object-fit:cover; opacity:0 }
  .stage video.under { opacity:1 }
  .stage video.on { z-index:-2; opacity:1; transition:opacity 1.2s }
  .stage::after { content:""; position:absolute; inset:0; z-index:-1; pointer-events:none; background:linear-gradient(to top,#000 0,#000000f2 22%,#000000b8 48%,#0000008c 60%,#0000 88%), linear-gradient(#00000073,#0000 7rem) }
  .pitch { padding:0 var(--gutter) }
  .pitch p { margin-top:.7rem; font-size:1.1875rem }
  .pitch .button { margin-top:1.2rem }
  .strip { --gap:.9rem; --w:clamp(6.6rem,min((100vw - 2 * var(--gutter) - 7 * var(--gap) - 1.4rem) / 8,18svh),13rem); display:flex; gap:calc(var(--gap) + 1.4rem); margin-top:1.8rem; padding:.3rem var(--gutter) 1.6rem; overflow-x:auto; scrollbar-width:none }
  .strip h2 { font-size:1rem; font-weight:600; font-variation-settings:normal; letter-spacing:0; line-height:1.4 }
  .strip ul { display:flex; gap:var(--gap); margin-top:.6rem }
  .strip li { position:relative; flex:none; width:var(--w) }
  .strip .blank { font-size:.875rem }
  .strip .current .poster { outline:3px solid #fff; outline-offset:2px }
  /* What is playing, on the poster it plays for. The rest of the poster is still the collection's link. */
  .now { position:absolute; inset:0 0 auto; display:flex; flex-direction:column; justify-content:space-between; height:calc(1.5 * var(--w)); border-radius:10px; overflow:hidden; pointer-events:none }
  .strip li:not(.current) .now { visibility:hidden }
  .now > * { pointer-events:auto }
  .now button { position:relative; display:grid; place-items:center; width:1.7rem; height:1.7rem; margin:.45rem .45rem 0 auto; padding:0; border-radius:50%; background:#000000b3 }
  .now button[hidden] { display:none }
  .now button:hover { background:#3a3a3c }
  .now button::after { content:""; position:absolute; inset:-.45rem }
  .now svg { width:1.05rem; height:1.05rem; fill:currentColor; stroke:currentColor; stroke-width:2.4; stroke-linecap:round; stroke-linejoin:round }
  .strip .now a { margin-top:auto; padding:1.8rem .65rem .55rem; background:linear-gradient(#0000,#000000a6 1.8rem,#000000d9); font-size:.8125rem; font-weight:500; line-height:1.3; text-wrap:balance }
  .strip .now a:hover { text-decoration:underline }
  .make { display:grid; grid-template-columns:minmax(0,4fr) minmax(0,7fr); gap:clamp(1.5rem,5vw,5rem); align-items:center }
  .make img { display:block; width:100%; height:auto; border-radius:10px; outline:1px solid var(--edge); outline-offset:-1px }
  .make div > * + * { margin-top:1.1rem }
  .get > p { margin-top:.7rem }
  .get .button { margin-top:1.5rem; padding:.85rem 1.9rem; border-radius:12px; font-size:1.3125rem }
  .get ul { display:grid; gap:.5rem; margin-top:2.2rem }
  @media (max-width:860px) { .make { grid-template-columns:1fr } }
  @media (prefers-reduced-motion:reduce) { .stage video.on { transition:none } }`;

function render({ title, description, path, picture = SHOWCASE, main, above = "", css = "", script = "", policy = "", status = 200, listed = true }) {
  const h = headers({ privateLink: !listed });
  const scripts = script + (/<ul class="posters">.* data-clip=/s.test(main) ? `\n<script type="module" src="/hover.js"></script>` : "");
  h.set("Content-Type", "text/html; charset=utf-8");
  h.set("Content-Security-Policy", `default-src 'none'; img-src 'self' data:; media-src 'self'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'${scripts ? "; script-src 'self'" : ""}${policy}`);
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
<meta property="og:image" content="${e(image)}">${picture.width ? `
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="${picture.width}">
<meta property="og:image:height" content="${picture.height}">` : ""}
<meta property="og:image:alt" content="${e(picture.alt)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="${e(title)}">
<meta name="twitter:description" content="${e(description)}">
<meta name="twitter:image" content="${e(image)}">` : `
<meta name="robots" content="noindex, nofollow">`;
  const masthead = `<header class="masthead"><a href="/">Lerping@Home</a><nav><a href="/screensavers">Screensavers</a><a href="/collections">Collections</a></nav></header>`;
  return new Response(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${e(title)}${title.includes("Lerping@Home") ? "" : " · Lerping@Home"}</title>${tags}
<link rel="icon" href="/images/icon.png"><link rel="apple-touch-icon" href="/images/icon-large.png">
<style>${CSS}${css}
</style>${scripts}
</head>
<body>
${above ? above(masthead) : masthead}
<main>${main}</main>
<footer><a href="/screensavers">Screensavers</a><a href="/collections">Collections</a><a href="/#get">Get the app</a><a href="${SOURCE}">Source and credits</a></footer>
</body>
</html>`, { status, headers: h });
}

const nameOf = (owner) => owner === "lerping" ? "Lerping@Home" : owner;
const by = (row) => nameOf(row.owner);
const authorPath = (owner) => `/by/${owner}`;
// A page cannot ask whether the app is installed, so it offers the app only to
// someone who has pressed the button. docs/open.js shows the line.
const open = (link, primary = true) => `<a class="button${primary ? " primary" : ""}" href="lerp://${e(link)}" data-open>Open in Lerping</a>`;
const UNOPENED = `<p class="dim" role="status" id="unopened" hidden>Didn’t open? <a href="/#get">Get the app</a></p>`;
const OPEN_SCRIPT = `<script defer src="/open.js"></script>`;
const works = (row) => Map.groupBy(JSON.parse(row.items), (item) => `${item.shader} ${item.source ?? ""}`);
const many = (row) => works(row).size === 1 ? "1 screensaver" : `${works(row).size} screensavers`;

// What about.json says of a listing the app ships. Anyone else's says what its
// author wrote.
const aboutOf = (row) => row.built_in ? ABOUT[`${row.kind}s`][row.slug] : undefined;
/// The sentences that fit in a search result, and always the first.
const opening = (text) => text.match(/^.{0,159}[.!?](?=\s|$)/u)?.[0] ?? text.match(/^.*?[.!?](?=\s|$)/u)[0];
function blurb(row) {
  const about = aboutOf(row);
  if (about) return opening(about.about);
  const fact = `${row.kind === "screensaver" ? "A screensaver" : many(row)} for Mac by ${by(row)}.`;
  return row.summary ? `${row.summary.replace(/([^.!?…])$/u, "$1.")} ${fact}` : fact;
}

// scripts/hover.mjs recorded what a poster plays; docs/hover.js plays it in the grids.
const poster = (digest, alt, lazy) => `<img class="poster" src="${blobPath(digest)}" alt="${e(alt)}"${HOVER[digest] ? ` data-clip="/clips/${HOVER[digest]}.mp4"` : ""}${lazy ? ' loading="lazy"' : ""}>`;
/// What a poster shows. A collection often borrows one from a screensaver in it.
const depicted = (digest, catalogue) => {
  const known = digest && [...catalogue.values()].find((shipped) => shipped.poster === digest);
  return known ? ABOUT.screensavers[known.slug]?.alt : undefined;
};
const tile = ({ image, title, note, href }) =>
  `<li><a href="${e(href)}">${image}<strong>${e(title)}</strong>${note ? `<span class="note">${e(note)}</span>` : ""}</a></li>`;

// What scripts/play.mjs found to look the same in a browser as in the app.
const playable = ({ shader, source }) => !source && Object.hasOwn(PLAY, shader);
const NEEDS_APP = `<svg viewBox="0 0 20 20" aria-hidden="true"><rect x="4" y="4" width="12" height="8.5" rx="1.3"/><path d="M2 15.5h16"/></svg><span>Needs the app</span>`;
/// An icon for what nothing in `items` plays in a browser.
const flag = (items, alone) => items.some(playable) ? "" : `<span class="needs"${alone ? ' tabindex="0"' : ""}>${NEEDS_APP}</span>`;
const art = (image, items, alone) => `<span class="art">${image}${flag(items, alone)}</span>`;
/// Posters, and by name whatever has no picture the site may show.
const gallery = (tiles, names) => `${tiles.length ? `<ul class="posters">${tiles.join("\n")}</ul>` : ""}${
  names.length ? `<ul class="names" aria-label="Screensavers">${names.join("")}</ul>` : ""}`;

// What a collection holds, one entry to a screensaver. Only shipped ones have a
// public picture; the rest are named.
function contents(row, catalogue) {
  const tiles = [], names = [];
  for (const items of works(row).values()) {
    const [{ title, shader, preset, source }] = items;
    const known = source ? null : catalogue.get(shader);
    const name = known?.title ?? (preset && title.endsWith(` · ${preset}`) ? title.slice(0, -` · ${preset}`.length) : title);
    const note = items.map((item) => item.preset).filter((look) => look && look !== "*").join(", ");
    if (known?.poster) tiles.push(tile({ image: art(poster(known.poster, depicted(known.poster, catalogue) ?? name, true), items), title: name, note, href: pagePath(known) }));
    else names.push(`<li>${known ? `<a href="${e(pagePath(known))}">${e(name)}${flag(items)}</a>` : `${e(name)}${flag(items, true)}`}</li>`);
  }
  return `<section>${gallery(tiles, names)}</section>`;
}

function looks(row, catalogue) {
  const items = JSON.parse(row.items);
  const names = items.some((item) => item.preset === "*") && !items[0].source
    ? JSON.parse(catalogue.get(items[0].shader)?.presets ?? "[]") : items.map((item) => item.preset).filter((name) => name && name !== "*");
  return names.length ? `<ul class="names dim" aria-label="Looks">${names.map((name) => `<li>${e(name)}</li>`).join("")}</ul>` : "";
}

// Unfurlers crop to a landscape frame and would take the middle out of a
// portrait poster, so they get the card made from it when it was reviewed.
function preview(row, alt = `Poster for ${row.title}`) {
  return row.card ? { path: blobPath(row.card), width: 1200, height: 630, alt }
    : row.poster ? { path: blobPath(row.poster), width: row.poster_width, height: row.poster_height, alt } : SHOWCASE;
}

async function listingPage(ctx, row) {
  const catalogue = await shipped(ctx, [row]);
  const cover = coverOf(row, catalogue);
  const known = row.kind === "screensaver" && row.built_in ? catalogue.get(JSON.parse(row.items)[0].shader) : null;
  const shelf = known?.shelf_slug ? known : null;
  const totals = [["like", row.likes], ["favorite", row.favorites], ["install", row.installs]]
    .filter(([, n]) => n).map(([word, n]) => `${n} ${word}${n === 1 ? "" : "s"}`).join(" · ");
  const alt = depicted(cover, catalogue) ?? `Poster for ${row.title}`, items = JSON.parse(row.items);
  const about = aboutOf(row), whole = row.kind === "collection";
  const said = about ? `<p>${e(about.about)}</p>${about.note ? `<p class="dim">${e(ABOUT.notes[about.note])}</p>` : ""}` : "";
  const given = row.kind === "screensaver" && playable(items[0]) ? PLAY[items[0].shader] : null;
  const play = given ? `<button class="primary" hidden data-play="/play/${given.piece}.json" data-title="${e(row.title)}"${
    items[0].preset && items[0].preset !== "*" ? ` data-look="${e(items[0].preset)}"` : ""}${
    given.features ? ` data-features="${given.features.join(" ")}"` : ""}>Play${given.bytes ? ` · ${Math.round(given.bytes / 1e6)} MB` : ""}</button>` : "";
  const main = `<article${cover ? ` class="share${whole ? " lead" : ""}"><div>${art(poster(cover, alt), items, true)}</div>` : ">"}<div class="facts">
${shelf ? `<p><a href="${e(pagePath({ kind: shelf.shelf_kind, owner: shelf.shelf_owner, slug: shelf.shelf_slug }))}">${e(shelf.shelf_title)}</a></p>
` : ""}<h1>${e(row.title)}</h1><p class="dim">By <a href="${e(authorPath(row.owner))}">${e(by(row))}</a></p>
${row.summary ? `<p>${e(row.summary)}</p>` : ""}${whole ? "" : said + looks(row, catalogue)}${totals ? `<p class="dim">${totals}</p>` : ""}
<div class="actions">${play}${open(row.id, !given)}</div>${UNOPENED}
${row.license ? `<p class="dim">License: ${e(row.license)}</p>` : ""}${row.built_in ? "" : `<details class="dim"><summary>Report</summary>
<form method="post" action="/api/v1/reports"><input type="hidden" name="target" value="${e(row.id)}">
<label>What is wrong? <input type="text" name="reason" required maxlength="1000"></label><button>Send</button></form></details>`}
</div>${whole && said ? `<div class="about">${said}</div>` : ""}</article>${whole ? contents(row, catalogue) : ""}`;
  const up = shelf ? pagePath({ kind: shelf.shelf_kind, owner: shelf.shelf_owner, slug: shelf.shelf_slug }) : row.kind === "collection" ? "/collections" : "/screensavers";
  const title = `${row.title}${whole ? `: ${many(row)}` : " screensaver"} for Mac${row.built_in ? "" : ` by ${by(row)}`}`;
  return render({ title, description: blurb(row), path: pagePath(row), picture: preview(row, alt), main,
    script: `\n<script defer src="/close.js" data-up="${e(up)}"></script>${OPEN_SCRIPT}${given ? `<script type="module" src="/play/player.js"></script>` : ""}`,
    policy: given ? "; connect-src 'self'; worker-src 'self'" : "" });
}

const builtIn = async (ctx) => (await ctx.db.prepare(`SELECT * FROM public_listings
  WHERE built_in = 1 AND kind = 'collection' ORDER BY position`).all()).results;
const cover = (row, catalogue, lazy) => {
  const digest = coverOf(row, catalogue);
  return art(digest ? poster(digest, "", lazy) : `<span class="poster blank">${e(row.summary)}</span>`, JSON.parse(row.items));
};
const shelf = (title, rows, catalogue) => rows.length ? `<section><h2>${title}</h2><ul class="posters">${rows.map((row) => tile({
  image: cover(row, catalogue, true), title: row.title, note: coverOf(row, catalogue) ? row.summary : "", href: pagePath(row) })).join("\n")}</ul></section>` : "";

/// The front door: a Mac that has gone idle, playing what is in the collections
/// lined up along the bottom of its screen.
async function homePage(ctx) {
  const [ours, { rows: theirs }] = await Promise.all([builtIn(ctx), browse(ctx, { kind: "collection", sort: "top", q: "", cursor: null })]);
  const catalogue = await shipped(ctx, [...ours, ...theirs]);
  const shown = Object.values(CLIPS).map(({ shader }) => catalogue.get(shader)).filter(Boolean).map((known) => `${known.kind}/${known.owner}/${known.slug}`);
  // A capture's listing says whose it is, and its license asks for that here too.
  const { results } = await ctx.db.prepare(`SELECT id, title, summary FROM public_listings WHERE id IN (SELECT value FROM json_each(?))`).bind(JSON.stringify(shown)).all();
  const named = new Map(results.map((row) => [row.id, row.summary || row.title]));
  const clipOf = (row) => {
    const clip = CLIPS[row.slug], known = clip && catalogue.get(clip.shader);
    return known && { video: `/clips/${clip.video}.mp4`, still: `/clips/${clip.still}.jpg`, name: named.get(`${known.kind}/${known.owner}/${known.slug}`), href: pagePath(known) };
  };
  const first = ours.map(clipOf).find(Boolean);
  const entry = (row) => {
    const clip = clipOf(row);
    return `<li${clip ? ` data-video="${clip.video}" data-still="${clip.still}"${clip.video === first.video ? ' class="current"' : ""}` : ""}><a href="${e(pagePath(row))}">${cover(row, catalogue)}<strong>${e(row.title)}</strong></a>${
      clip ? `<div class="now"><button hidden aria-label="Pause"><svg viewBox="0 0 20 20" aria-hidden="true"><path d="M7 5v10M13 5v10"/></svg></button><a href="${e(clip.href)}">${e(clip.name)}</a></div>` : ""}</li>`;
  };
  const strip = TIERS.map(([tier, title]) => [title, ours.filter((row) => row.tier === tier)]).filter(([, rows]) => rows.length)
    .map(([title, rows]) => `<section><h2>${title}</h2><ul>${rows.map(entry).join("")}</ul></section>`).join("");
  return render({
    title: "Lerping@Home: screensavers for Mac", path: "/", css: HOME_CSS,
    description: "Collections of screensavers for Mac, drawn live by its graphics chip: landscapes, 3D captures, simulations, fractals and more. Free and open source.",
    script: `\n<script type="module" src="/home.js"></script>`,
    above: (masthead) => `<div class="stage">${first ? `<video class="on" muted playsinline preload="none" poster="${first.still}" src="${first.video}"></video><video muted playsinline></video>` : ""}
${masthead}
<div><div class="pitch"><h1>Screensavers for Mac</h1><p>Pick a collection. Your Mac plays it when you step away.</p><a class="button primary" href="#get">Get the app</a></div>
<div class="strip">${strip}</div></div></div>`,
    main: `${shelf("From the community", theirs.slice(0, 12), catalogue)}
<section class="make"><div><h2>Make your own</h2>
<p>In the app, none of these are videos. Each one is a small program that your Mac’s graphics chip runs while you watch.</p>
<p>The app shows the program beside the picture. Change a number and the picture changes with it. Keep your version, or publish a collection for other people to install and vote on.</p></div>
<img src="/images/playground.jpg" width="1600" height="988" loading="lazy" alt="LerpPlayground, with the source of a water screensaver on the left, the picture in the middle and its sliders on the right"></section>
<section class="get" id="get"><h2>Get the app</h2>
<p>More than 90 screensavers, free. You choose which ones play.</p>
<a class="button primary" href="${SOURCE}/releases/latest/download/LerpPlayground.dmg">Download for Mac</a>
<p class="dim">Needs macOS 14 or later and Apple silicon. About 700 MB.</p>
<ul>
<li>On a phone, or want to look first? <a href="/screensavers?plays=browser">Play some in your browser</a></li>
<li>Want to change the code? <a href="${SOURCE}#install">Build it from GitHub</a></li>
</ul></section>`,
  });
}

async function collectionsPage(ctx, cursor) {
  const { rows, next } = await browse(ctx, { kind: "collection", sort: "top", q: "", cursor });
  const ours = cursor ? [] : await builtIn(ctx);
  const catalogue = await shipped(ctx, [...ours, ...rows]);
  return render({
    title: "Screensaver collections for Mac", description: "Sets of screensavers for Mac, drawn live on the GPU: fractals, simulations, 3D captures, gradients and more.",
    path: "/collections", listed: !cursor, css: SHELF_CSS,
    main: `<h1>Collections</h1>${TIERS.map(([tier, title]) => shelf(title, ours.filter((row) => row.tier === tier), catalogue)).join("")}${shelf("Community", rows, catalogue)}${
      next ? `<p><a class="button" href="/collections?cursor=${encodeURIComponent(next)}">More</a></p>` : ""}${cursor ? "" : `<section class="about"><h2>What a collection is</h2>
<p>A set of screensavers that belong together. Open one here to see everything in it, and play the ones that run in a browser. Install one and everything in it joins what your Mac plays when it is idle. Remove it and the rest stay as they were. Install it again and your picks inside it come back.</p>
<p>The first time you open the app it offers the four recommended collections, and the extras are there when you want them. The Minecraft one is drawn with your own copy of the game, so it appears only in an app you build from the code.</p>
<p>Anyone with the app can publish one, under any free name and without an email address. A person checks each one before it is listed here, because a screensaver is code that runs on your Mac. Once it is up, people can like it, dislike it or keep it as a favorite.</p></section>`}`,
  });
}

function tiles(rows, catalogue, credited) {
  const [pictured, bare] = [true, false].map((want) => rows.filter((row) => Boolean(coverOf(row, catalogue)) === want));
  return gallery(pictured.map((row) => tile({ image: cover(row, catalogue, true), title: row.title, note: credited ? `By ${row.owner}` : "", href: pagePath(row) })),
    bare.map((row) => `<li><a href="${e(pagePath(row))}">${e(row.title)}${flag(JSON.parse(row.items))}</a></li>`));
}
/// Shipped screensavers, a section to each collection.
const byCollection = (rows, catalogue) => [...Map.groupBy(rows, (row) => row.shelf_slug)].map(([, list]) => {
  const [{ shelf_title, shelf_kind, shelf_owner, shelf_slug }] = list;
  return `<section><h2>${shelf_slug ? `<a href="${e(pagePath({ kind: shelf_kind, owner: shelf_owner, slug: shelf_slug }))}">${e(shelf_title)}</a>` : "More"}</h2>${tiles(list, catalogue)}</section>`;
});

/// Everything one author has on show: collections, then screensavers.
async function authorPage(ctx, owner) {
  const rows = await byOwner(ctx, owner);
  if (!rows.length) return unavailable(404);
  const catalogue = await shipped(ctx, rows), name = nameOf(owner);
  const [collections, screensavers] = ["collection", "screensaver"].map((kind) => rows.filter((row) => row.kind === kind));
  const count = (n, word) => n ? `${n} ${word}${n === 1 ? "" : "s"}` : "";
  const total = [count(collections.length, "collection"), count(screensavers.length, "screensaver")].filter(Boolean).join(" and ");
  const alone = owner === "lerping" ? byCollection(await searchShipped(ctx, ""), catalogue).join("")
    : screensavers.length ? `<section><h2>Screensavers</h2>${tiles(screensavers, catalogue)}</section>` : "";
  return render({ title: `Screensavers by ${name}`, description: `${total} for Mac by ${name}.`, path: authorPath(owner), css: SEARCH_CSS,
    picture: owner === "lerping" ? SHOWCASE : preview(rows[0]),
    main: `<h1>${e(name)}</h1><div class="found">${shelf("Collections", collections, catalogue)}${alone}</div>` });
}

/// Every screensaver, or the ones that match, by collection.
async function searchPage(ctx, query) {
  const q = (query.get("q") ?? "").trim(), here = query.get("plays") === "browser", cursor = query.get("cursor");
  const { rows, next } = await browse(ctx, { kind: "screensaver", sort: "top", q, cursor, shaders: here ? Object.keys(PLAY) : null });
  const ours = cursor ? [] : (await searchShipped(ctx, q)).filter((row) => !here || JSON.parse(row.items).some(playable));
  const catalogue = await shipped(ctx, rows);
  const link = (more) => {
    const text = new URLSearchParams(Object.entries({ q, plays: here ? "browser" : "", ...more }).filter(([, value]) => value)).toString();
    return e(`/screensavers${text && `?${text}`}`);
  };
  const groups = byCollection(ours, catalogue);
  if (rows.length) groups.push(`<section><h2>Community</h2>${tiles(rows, catalogue, true)}</section>`);
  return render({
    title: "Screensavers for Mac", path: "/screensavers", listed: !q && !here && !cursor, css: SEARCH_CSS,
    description: "Every Lerping@Home screensaver for Mac: landscapes, 3D captures, simulations, fractals, gradients and patterns. Many play right in the browser.",
    main: `<div><h1>Screensavers</h1>${q || here || cursor ? "" : `<p class="lede">Every screensaver here is drawn live by your Mac instead of playing a video. They are grouped by collection, from landscapes and 3D captures to fractals and printing dots. Many of them also play in this browser, so you can try one before you get the app.</p>`}
<form class="search" action="/screensavers"><input type="search" name="q" value="${e(q)}" maxlength="80" aria-label="Search">${here ? `<input type="hidden" name="plays" value="browser">` : ""}<button>Search</button></form>
<nav class="choice" aria-label="Show">${[["All", ""], ["Plays in the browser", "browser"]].map(([name, plays]) =>
      `<a class="button${here === Boolean(plays) ? ` primary" aria-current="true` : ""}" href="${link({ plays })}">${name}</a>`).join("")}</nav></div>
<div class="found">${groups.join("") || `<p>Nothing found.</p>`}${next ? `<p><a class="button" href="${link({ cursor: next })}">More</a></p>` : ""}</div>`,
  });
}

const note = (title, status, extra = "") => render({ status, listed: false, title, path: "",
  main: `<div class="facts"><h1>${title}</h1>${extra}<p><a href="/collections">Collections</a></p></div>` });
const unavailable = (status) => note(status === 410 ? "Withdrawn" : "Not found", status);
export const reportReceived = () => note("Report sent", 202);

/// A single piece, look or playlist shared from the app by its digest.
export function postcardPage(ctx, { entry, status = 200, privateLink = false }) {
  if (!entry) return unavailable(status);
  const { record, title, description, artist, lineage = [], license } = entry;
  const route = (other) => `/p/v1/${other.kind}/${other.id}`;
  const still = /^\/api\/v1\/blobs\/[0-9a-f]{64}$|^data:image\/webp;base64,[A-Za-z0-9+/=]+$/.test(entry.still ?? "") ? entry.still : null;
  const credits = lineage.map((from) => `<p class="dim">Remixed from ${from.id ? `<a href="${e(route(from))}">${e(from.title)}</a>` : e(from.title)} by ${e(from.artist.name)}</p>`).join("");
  const members = entry.members?.map((member) => `<li><a href="${e(route(member))}">${e(member.title)}</a></li>`).join("");
  return render({
    title, description: description ?? `A screensaver for Mac by ${artist.name}.`, path: `/p/v1/${record.kind}/${entry.id}`, listed: !privateLink,
    script: `\n${OPEN_SCRIPT}`,
    main: `<article${still ? ` class="share"><div><img class="poster" style="aspect-ratio:auto" src="${e(still)}" alt="Still from ${e(title)}"></div>` : ">"}<div class="facts">
<h1>${e(title)}</h1><p class="dim">By ${e(artist.name)}</p>${description ? `<p>${e(description)}</p>` : ""}${credits}${members ? `<ul class="names">${members}</ul>` : ""}
<div class="actions">${open(`open/v1/${record.kind}/${entry.id}`)}</div>${UNOPENED}
${license ? `<p class="dim">License: ${e(license)}</p>` : ""}</div></article>`,
  });
}

function plainText(body, type) {
  const h = headers();
  h.set("Content-Type", `${type}; charset=utf-8`);
  return new Response(body, { headers: h });
}
async function sitemap(ctx) {
  const { results } = await ctx.db.prepare(`SELECT kind, owner, slug, updated_at FROM public_listings
    ORDER BY built_in DESC, approved_at, id LIMIT 49000`).all();
  const pages = [{ path: "/" }, { path: "/screensavers" }, { path: "/collections" },
    ...[...new Set(results.map((row) => row.owner))].map((owner) => ({ path: authorPath(owner) })), ...results.map((row) => ({ path: pagePath(row), changed: row.updated_at.slice(0, 10) }))];
  return plainText(`<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${pages.map(({ path, changed }) => `<url><loc>${e(ORIGIN + path)}</loc>${changed ? `<lastmod>${changed}</lastmod>` : ""}</url>`).join("\n")}
</urlset>
`, "application/xml");
}

/// The Response for one of these pages, or undefined when it is not one.
export async function listingPages(ctx, url) {
  if (url.pathname === "/") return homePage(ctx);
  if (url.pathname === "/collections") return collectionsPage(ctx, url.searchParams.get("cursor"));
  if (url.pathname === "/screensavers") return searchPage(ctx, url.searchParams);
  // Pictures live under /api/, and a link preview obeys robots.txt.
  if (url.pathname === "/robots.txt") return plainText(`User-agent: *\nAllow: /\n\nSitemap: ${ORIGIN}/sitemap.xml\n`, "text/plain");
  if (url.pathname === "/sitemap.xml") return sitemap(ctx);
  const [, author] = url.pathname.match(AUTHOR) ?? [];
  if (author) return authorPage(ctx, author);
  if (!/^\/(?:[cs]|by)\//.test(url.pathname)) return undefined;
  const [, letter, owner, slug] = url.pathname.match(PAGE) ?? [];
  if (!letter) return unavailable(404);
  const { status, row } = await findListing(ctx, `${letter === "c" ? "collection" : "screensaver"}/${owner}/${slug}`);
  return row ? listingPage(ctx, row) : unavailable(status);
}
