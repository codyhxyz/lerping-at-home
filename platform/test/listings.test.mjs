import test from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { existsSync, readFileSync, readdirSync, rmSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { buildSeed, barred, credit } from "../scripts/seed.mjs";
import { address, metalSource } from "../src/listings.js";
import { jpegSize } from "../src/records.js";
import { SECRET, blobPath, digest, fixture, listen } from "./harness.mjs";
import about from "../src/about.json" with { type: "json" };
import clips from "../src/clips.json" with { type: "json" };
import hover from "../src/hover.json" with { type: "json" };
import play from "../src/play.json" with { type: "json" };

const ORIGIN = "https://lerping.codyh.xyz";
const COUNTS = { likes: 0, favorites: 0, installs: 0 };

// The smallest file with a JPEG's markers; `salt` makes distinct digests.
function jpeg(width, height, salt = 0) {
  return Buffer.from([255, 216, 255, 224, 0, 4, salt >> 8, salt & 255,
    255, 192, 0, 11, 8, height >> 8, height & 255, width >> 8, width & 255, 1, 1, 17, 0, 255, 217]);
}
// As `LerpPreview --collections-json` prints it.
const SHIPPED = {
  collections: [
    { id: "collection/lerping/fractals", title: "Fractals", summary: "Endless detail, slowly explored.", tier: "extra", cover: { shader: "mandelbulb", preset: null }, shaders: ["mandelbulb"] },
    { id: "collection/lerping/scenes", title: "Scenes", summary: "Places to rest your eyes on.", tier: "recommended", cover: { shader: "water", preset: null }, shaders: ["water", "overworld"] },
  ],
  screensavers: [
    { id: "screensaver/lerping/water", title: "Water", shader: "water", collection: "collection/lerping/scenes", presets: ["Deep", "It's Late"] },
    { id: "screensaver/lerping/overworld", title: "Overworld", shader: "overworld", collection: "collection/lerping/scenes", presets: [] },
    { id: "screensaver/lerping/mandelbulb", title: "Mandelbulb", shader: "mandelbulb", collection: "collection/lerping/fractals", presets: [] },
  ],
};
const WATER = jpeg(640, 960, 1), CARD = jpeg(1200, 630, 2), POSTER = jpeg(640, 960, 3);
const seedOf = (input = SHIPPED, posters = { water: WATER }) => buildSeed(input, {
  poster: (slug) => posters[slug] ?? null, card: ({ title }) => Buffer.concat([CARD, Buffer.from(title)]), isBarred: (shader) => shader === "overworld" ? "not ours" : null, creditOf: (shader) => shader === "mandelbulb" ? "Bulb by Daniel" : "",
});

const SIGN = `// lerp-param: glow float 0 1 = 0.5 "Glow"
// lerp-preset: Red glow=1
// lerp-preset: "Last Call" glow=0.1
fragment half4 lerpMain(float4 pos [[position]], const LerpUniforms& u) { return half4(u.glow); }
`;
const look = (extra) => ({ title: "Water · Deep", shader: "water", preset: "Deep", source: null, ...extra });
const upload = (...files) => Object.fromEntries(files.map((file) => [digest(file), Buffer.from(file).toString("base64")]));
const NIGHTS = {
  kind: "collection", slug: "neon-nights", title: "Neon Nights", summary: "Signs and rain", license: "MIT",
  items: [look(), { title: "Sign · Red", shader: "sign", preset: "Red", source: digest(SIGN) }],
  poster: digest(POSTER), uploads: upload(SIGN, POSTER),
};
const BUILT_IN_ONLY = { ...NIGHTS, items: [look()], poster: null, uploads: {} };
const ID = "collection/ada/neon-nights";

function platform(t, { seeded = true } = {}) {
  const f = fixture(t);
  const apply = (seed = seedOf()) => {
    for (const [name, bytes] of seed.blobs) f.contents.set(name, bytes);
    f.sqlite.exec("BEGIN"); f.sqlite.exec(seed.sql); f.sqlite.exec("COMMIT");
  };
  if (seeded) apply();
  const as = (token) => (path, options = {}) => f.call(path, { ...options, headers: { Authorization: `Bearer ${token}`, ...options.headers } });
  const admin = as(SECRET);
  async function account(handle) {
    const made = await f.call("/api/v1/accounts", { method: "POST" });
    assert.equal(made.status, 201);
    const { token } = await made.json();
    const user = Object.assign(as(token), { token });
    if (handle) assert.equal((await user("/api/v1/me", { method: "PUT", body: { handle } })).status, 200);
    return user;
  }
  const submit = (user, body) => user("/api/v1/listings", { body });
  const queue = async () => (await (await admin("/api/v1/admin/queue")).json()).queue;
  const review = (target, decision, extra) => admin("/api/v1/admin/reviews", { body: { target, decision, ...extra } });
  async function approve(user, body, extra) {
    const sent = await submit(user, body);
    assert.equal(sent.status, 202, await sent.clone().text());
    const { id } = await sent.json();
    const { target } = (await queue()).find((entry) => entry.id === id);
    const done = await review(target, "approve", extra);
    assert.equal(done.status, 200, await done.clone().text());
    return id;
  }
  const opine = (user, id, vote, favorite = false) => user(`/api/v1/opinions/${id}`, { method: "PUT", body: { vote, favorite } });
  const read = async (path, options) => (await f.call(path, options)).json();
  const ids = async (query) => (await read(`/api/v1/listings?${query}`)).listings.map((entry) => entry.id);
  return { ...f, apply, admin, account, submit, queue, review, approve, opine, read, ids };
}
const refused = async (response, status, message) => {
  const body = await response.text();
  assert.equal(response.status, status, body);
  if (message) assert.match(JSON.parse(body).error, message);
};

test("accounts are random tokens stored only as digests, and rate limited by address", async (t) => {
  const f = platform(t);
  const seen = [];
  f.env.ACCOUNT_LIMIT = { limit({ key }) { seen.push(key); return { success: seen.length <= 2 }; } };
  const make = (ip) => f.call("/api/v1/accounts", { method: "POST", headers: { "CF-Connecting-IP": ip } });
  const first = await make("2001:db8:1:2:aaaa::1");
  assert.equal(first.status, 201);
  assert.equal(first.headers.get("Cache-Control"), "no-store");
  const body = await first.json();
  assert.deepEqual(Object.keys(body), ["token"]);
  assert.match(body.token, /^[A-Za-z0-9_-]{43}$/);
  assert.equal(Buffer.from(body.token, "base64url").length, 32);
  assert.notEqual((await (await make("203.0.113.9")).json()).token, body.token);
  assert.equal((await make("2001:db8:1:2:bbbb::9")).status, 429);
  assert.deepEqual(seen, ["2001:db8:1:2", "203.0.113.9", "2001:db8:1:2"]);
  assert.equal(address(new Request(ORIGIN, { headers: { "CF-Connecting-IP": "2001:db8::1" } })), "2001:db8:0:0");
  const rows = f.sqlite.prepare("SELECT * FROM accounts").all();
  assert.ok(rows.some((row) => row.token_sha256 === digest(body.token)));
  assert.ok(!JSON.stringify(rows).includes(body.token));
});

test("every account route wants a token, and an account token opens no admin route", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  for (const [path, options] of [["/api/v1/me"], ["/api/v1/me", { method: "PUT", body: { handle: "bob" } }], ["/api/v1/me/listings"],
    ["/api/v1/listings", { body: NIGHTS }], ["/api/v1/opinions/collection/lerping/scenes", { method: "PUT", body: { vote: 1, favorite: false } }],
    ["/api/v1/installs/collection/lerping/scenes", { method: "POST" }]]) {
    await refused(await f.call(path, options), 401);
    await refused(await f.call(path, { ...options, headers: { Authorization: `Bearer ${"x".repeat(43)}` } }), 401);
  }
  for (const [path, options] of [["/api/v1/admin/queue"], ["/api/v1/admin/reports"], [`/api/v1/admin/blobs/${digest(WATER)}`],
    [`/api/v1/admin/queue?target=${ID}@1`], ["/api/v1/admin/blocks", { body: { handle: "ada", blocked: true } }],
    ["/api/v1/admin/reviews", { body: { target: `${ID}@1`, decision: "approve" } }]]) {
    await refused(await f.call(path, options), 401);
    await refused(await ada(path, options), 401);
  }
  const foreign = { headers: { Origin: "https://elsewhere.test" } };
  await refused(await ada("/api/v1/opinions/collection/lerping/scenes", { method: "PUT", body: { vote: 1, favorite: false }, ...foreign }), 403);
});

test("a handle is claimed once, never changes, and the reserved ones are never free", async (t) => {
  const f = platform(t);
  const ada = await f.account(), bob = await f.account();
  const claim = (user, handle) => user("/api/v1/me", { method: "PUT", body: { handle } });
  assert.deepEqual(await (await ada("/api/v1/me")).json(), { handle: null });
  for (const handle of ["a", "Ada", "ada.b", "ada/b", "-ada", "ada-", "a".repeat(41), "", 7, null, "ada\n"]) await refused(await claim(ada, handle), 400);
  for (const handle of ["lerping", "lerping-official", "admin", "support"]) await refused(await claim(ada, handle), 409, /taken/);
  assert.deepEqual(await (await claim(ada, "ada")).json(), { handle: "ada" });
  assert.equal((await claim(ada, "ada")).status, 200);
  await refused(await claim(ada, "ada-two"), 409, /already ada/);
  await refused(await claim(bob, "ada"), 409, /taken/);
  assert.deepEqual(await (await ada("/api/v1/me")).json(), { handle: "ada" });
  assert.deepEqual(await (await bob("/api/v1/me")).json(), { handle: null });
  await refused(await f.submit(bob, NIGHTS), 409, /handle/);
  assert.throws(() => f.sqlite.exec("INSERT INTO listings (id, kind, owner, slug, account_id) SELECT 'collection/lerping/mine', 'collection', 'lerping', 'mine', id FROM accounts LIMIT 1"), /constraint/);
});

test("opinions and installs count once however often and concurrently they are sent", async (t) => {
  const f = platform(t);
  const ada = await f.account(), bob = await f.account();
  const id = "collection/lerping/scenes";
  const body = async (response) => { assert.equal(response.status, 200, await response.clone().text()); return response.json(); };
  assert.deepEqual(await body(await f.opine(ada, id, 1, true)), { likes: 1, favorites: 1, installs: 0 });
  assert.deepEqual(await body(await f.opine(ada, id, 1, true)), { likes: 1, favorites: 1, installs: 0 });
  await Promise.all(Array.from({ length: 20 }, (_, i) => f.opine(i % 2 ? ada : bob, id, 1, false)));
  assert.deepEqual(await body(await f.opine(bob, id, 1, true)), { likes: 2, favorites: 1, installs: 0 });
  assert.deepEqual(await body(await f.opine(ada, id, -1, true)), { likes: 1, favorites: 2, installs: 0 });
  assert.equal(f.sqlite.prepare("SELECT dislikes FROM listings WHERE id = ?").get(id).dislikes, 1);
  const installs = await Promise.all(Array.from({ length: 6 }, () => ada(`/api/v1/installs/${id}`, { method: "POST" })));
  assert.deepEqual(await body(installs.at(-1)), { likes: 1, favorites: 2, installs: 1 });
  assert.deepEqual(await body(await f.opine(ada, id, 0, false)), { likes: 1, favorites: 1, installs: 1 });
  const row = f.sqlite.prepare("SELECT likes, dislikes, favorites, installs FROM listings WHERE id = ?").get(id);
  const truth = f.sqlite.prepare(`SELECT SUM(vote = 1) AS likes, SUM(vote = -1) AS dislikes, SUM(favorite) AS favorites,
    (SELECT COUNT(*) FROM installs) AS installs FROM opinions WHERE listing_id = ?`).get(id);
  assert.deepEqual({ ...row }, { ...truth });
  for (const bad of [{ vote: 2, favorite: false }, { vote: 1 }, { vote: "1", favorite: true }, { vote: 1, favorite: 1 }, { vote: 1, favorite: true, x: 1 }]) {
    await refused(await ada(`/api/v1/opinions/${id}`, { method: "PUT", body: bad }), 400);
  }
  await refused(await f.opine(ada, "collection/lerping/nothing", 1), 404);
  await refused(await ada("/api/v1/installs/collection/lerping/nothing", { method: "POST" }), 404);
  await refused(await ada("/api/v1/installs/lerping/scenes", { method: "POST" }), 404);

  const counts = await f.read("/api/v1/listings/counts", { body: { ids: [id, "screensaver/lerping/water", "collection/nobody/here"] } });
  assert.deepEqual(counts, { counts: { [id]: { likes: 1, favorites: 1, installs: 1 }, "screensaver/lerping/water": COUNTS } });
  await refused(await f.call("/api/v1/listings/counts", { body: { ids: Array(201).fill(id) } }), 400);
});

test("a submission is invisible to everyone else until it is approved", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  const sent = await f.submit(ada, NIGHTS);
  assert.equal(sent.status, 202, await sent.clone().text());
  assert.deepEqual(await sent.json(), { id: ID, state: "pending" });
  assert.ok(f.contents.has(digest(SIGN)));
  async function hidden(message) {
    for (const user of [f.call, bob, ada]) {
      for (const path of [`/api/v1/listings/${ID}`, "/c/ada/neon-nights", blobPath(digest(SIGN)), blobPath(digest(POSTER))]) {
        assert.equal((await user(path)).status, 404, `${path} ${message}`);
      }
    }
    assert.deepEqual(await f.read("/api/v1/listings"), { listings: [], next: null });
    assert.doesNotMatch(await (await f.call("/collections")).text(), /Neon|neon/);
    assert.doesNotMatch(await (await f.call("/sitemap.xml")).text(), /neon/);
    await refused(await f.opine(bob, ID, 1), 404);
    await refused(await f.call("/api/v1/reports", { body: { target: ID, reason: "?" } }), 404);
    assert.deepEqual((await f.read("/api/v1/listings/counts", { body: { ids: [ID] } })).counts, {});
    assert.deepEqual((await (await bob("/api/v1/me/listings")).json()).listings, []);
  }
  await hidden("while pending");
  assert.deepEqual((await (await ada("/api/v1/me/listings")).json()).listings, [{ id: ID, title: "Neon Nights", state: "pending", reason: null, live: false }]);

  const [{ target }] = await f.queue();
  assert.equal(target, `${ID}@1`);
  const entry = await (await f.admin(`/api/v1/admin/queue?target=${target}`)).json();
  assert.deepEqual(entry.items, NIGHTS.items);
  assert.deepEqual([entry.sources, entry.poster, entry.license, entry.live], [[digest(SIGN)], digest(POSTER), "MIT", null]);
  const source = await f.admin(`/api/v1/admin/blobs/${digest(SIGN)}`);
  assert.equal(await source.text(), SIGN);
  await refused(await f.review(entry.target, "reject"), 400, /reason/);
  assert.equal((await f.review(entry.target, "reject", { reason: "Not yours" })).status, 200);
  await hidden("after rejection");
  assert.deepEqual((await (await ada("/api/v1/me/listings")).json()).listings, [{ id: ID, title: "Neon Nights", state: "rejected", reason: "Not yours", live: false }]);
  await refused(await f.review(entry.target, "approve"), 409, /already rejected/);
  assert.deepEqual(await f.queue(), []);
});

test("approval serves the listing in the contract's shape, with its poster and source", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  // A Swift encoder drops nil members instead of writing null.
  const { source, ...bare } = look();
  await f.approve(ada, { ...NIGHTS, items: [bare, NIGHTS.items[1]] }, { card: CARD.toString("base64") });
  const entry = await f.read(`/api/v1/listings/${ID}`);
  assert.match(entry.updatedAt, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  assert.deepEqual(entry, {
    id: ID, kind: "collection", owner: "ada", slug: "neon-nights", title: "Neon Nights", summary: "Signs and rain",
    poster: blobPath(digest(POSTER)), builtIn: false, version: 1, updatedAt: entry.updatedAt, counts: COUNTS, items: NIGHTS.items,
  });
  assert.deepEqual(await f.read("/api/v1/listings?kind=collection&sort=new"), { listings: [entry], next: null });
  assert.deepEqual(await f.ids("kind=screensaver"), []);
  assert.deepEqual(await f.ids("q=RAIN"), [ID]);
  assert.deepEqual(await f.ids("q=ada/neon"), [ID]);
  assert.deepEqual(await f.ids("q=%25"), []);
  const poster = await f.call(entry.poster);
  assert.equal(poster.headers.get("Content-Type"), "image/jpeg");
  assert.equal(poster.headers.get("X-Robots-Tag"), null);
  const metal = await f.call(blobPath(digest(SIGN)));
  assert.equal(await metal.text(), SIGN);
  assert.equal(metal.headers.get("Content-Disposition"), "attachment");
  assert.match(metal.headers.get("Content-Type"), /^text\/plain/);
  assert.equal((await f.call(`/api/v1/listings/${ID}`)).headers.get("Cache-Control"), "no-store");
});

test("an update waits beside the approved version and leaks nothing until it is approved", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  await f.approve(ada, NIGHTS);
  await f.opine(bob, ID, 1, true);
  const before = await f.read(`/api/v1/listings/${ID}`);
  const secret = SIGN.replace("glow=1", "glow=0.9"), poster = jpeg(640, 960, 9);
  const update = { ...NIGHTS, title: "Quiet Nights", summary: "Redrawn", poster: digest(poster), uploads: upload(secret, poster),
    items: [{ title: "Sign · Red", shader: "sign", preset: "Red", source: digest(secret) }] };
  const leaks = async () => {
    assert.deepEqual(await f.read(`/api/v1/listings/${ID}`), before);
    for (const path of ["/c/ada/neon-nights", "/collections", "/api/v1/listings", "/sitemap.xml"]) {
      const body = await (await f.call(path)).text();
      for (const word of ["Quiet", "Redrawn", digest(secret), digest(poster)]) assert.ok(!body.includes(word), `${path} shows ${word}`);
    }
    assert.equal((await f.call(blobPath(digest(secret)))).status, 404);
    assert.equal((await f.call(blobPath(digest(poster)))).status, 404);
    assert.equal((await f.call(blobPath(digest(SIGN)))).status, 200);
  };
  assert.equal((await f.submit(ada, update)).status, 202);
  await leaks();
  const [stale] = await f.queue();
  assert.equal(stale.live, 1);
  // The author sends another before the first is read: only the newest waits,
  // and approving the one that was read no longer does anything.
  assert.equal((await f.submit(ada, { ...update, title: "Quieter Nights" })).status, 202);
  assert.equal((await f.queue()).length, 1);
  await refused(await f.review(stale.target, "approve"), 409, /already replaced/);
  await leaks();
  const [current] = await f.queue();
  assert.equal((await f.review(current.target, "reject", { reason: "Too dark" })).status, 200);
  await leaks();
  // Whatever became of the update, there is a page to link to.
  assert.deepEqual((await (await ada("/api/v1/me/listings")).json()).listings,
    [{ id: ID, title: "Quieter Nights", state: "rejected", reason: "Too dark", live: true }]);

  await f.approve(ada, { ...update, title: "Quiet Nights" });
  const after = await f.read(`/api/v1/listings/${ID}`);
  assert.equal(after.title, "Quiet Nights");
  assert.ok(after.version > before.version);
  assert.deepEqual(after.counts, { likes: 1, favorites: 1, installs: 0 });
  assert.equal((await f.call(blobPath(digest(secret)))).status, 200);
  assert.equal((await f.call(blobPath(digest(SIGN)))).status, 404, "a version no longer shown serves nothing");
  await refused(await f.submit(bob, { ...NIGHTS, uploads: upload(POSTER) }), 400, /Missing upload for sign/);
});

test("submissions are checked field by field", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  const bad = async (change, status = 400, message) => refused(await f.submit(ada, { ...NIGHTS, ...change }), status, message);
  for (const slug of ["a", "Neon", "neon.nights", "neon/nights", "-neon", "a".repeat(41), null]) await bad({ slug });
  for (const kind of ["shelf", "constructor", undefined]) await bad({ kind });
  for (const title of ["", " ", "x".repeat(81), "é".repeat(41), "a\u202eb", "a\u2066b", "a\u200fb", "a\nb", "a\u0000b", "a\u2028b", "\u200b", "\ue000 \u200d", 5]) await bad({ title });
  for (const summary of ["x".repeat(161), "a\u202eb", "\t", null]) await bad({ summary });
  for (const license of [null, "", "Mine", "MIT\n"]) await bad({ license });
  await bad({ extra: 1 });
  await bad({ items: [] });
  await bad({ items: Array.from({ length: 101 }, (_, i) => look({ title: `${i}` })) });
  for (const change of [{ shader: "../water" }, { shader: "Water" }, { shader: "a.b" }, { title: "" }, { title: "\u202e" }, { preset: "" }, { preset: "Defaults" },
    { preset: " DEFAULTS" }, { preset: " * " }, { preset: "De\u200bep" }, { preset: "\ue000a" }, { preset: 'a"b' }, { preset: "../Deep" }, { preset: "/Deep" }, { preset: "a/.." },
    { preset: 3 }, { source: "abc" }, { extra: true }]) await bad({ items: [look(change)], poster: null, uploads: {} });
  await bad({ ...BUILT_IN_ONLY, items: [look({ preset: "AC/DC ..and then" })] }, 422, /no preset called/);
  await bad({ items: [look(), look({ title: "Again" })] }, 400, /twice/);
  await bad({ ...BUILT_IN_ONLY, items: [look({ shader: "lava-lamp" })] }, 422, /no built-in screensaver called lava-lamp/);
  await bad({ ...BUILT_IN_ONLY, items: [look({ preset: "Shallow" })] }, 422, /no preset called Shallow/);
  await bad({ items: [{ ...NIGHTS.items[1], preset: "Blue" }] }, 422, /no preset called Blue/);
  await bad({ uploads: upload(POSTER) }, 400, /Missing upload for sign/);
  await bad({ uploads: upload(SIGN) }, 400, /Missing upload for the poster/);
  await bad({ uploads: { ...NIGHTS.uploads, ...upload("other") } }, 400, /Unexpected/);
  await bad({ uploads: { ...NIGHTS.uploads, [digest(SIGN)]: Buffer.from("other").toString("base64") } }, 400, /Digest mismatch/);
  const twin = SIGN + "//";
  await bad({ items: [NIGHTS.items[1], { ...NIGHTS.items[1], preset: null, source: digest(twin) }], uploads: { ...NIGHTS.uploads, ...upload(twin) } }, 400, /two different sources/);
  await bad({ kind: "screensaver" }, 400, /one shader/);
  const png = Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), Buffer.alloc(40)]);
  const heavy = Buffer.concat([POSTER, Buffer.alloc(1024 * 1024)]);
  for (const poster of [png, Buffer.from([255, 216, 255, 224]), heavy, jpeg(960, 640), jpeg(0, 0), jpeg(4000, 6000)]) {
    await bad({ poster: digest(poster), uploads: upload(SIGN, poster) }, 400, /Poster/);
  }
  assert.equal(f.sqlite.prepare("SELECT COUNT(*) AS n FROM listings WHERE built_in = 0").get().n, 0);
  assert.ok(!f.contents.has(digest(SIGN)), "nothing is stored for a refused submission");

  for (const preset of [null, "*", "Deep", "It's Late"]) assert.equal((await f.submit(ada, { ...BUILT_IN_ONLY, items: [look({ preset })] })).status, 202);
  const alone = { ...NIGHTS, kind: "screensaver", slug: "sign", items: [null, "Red", "Last Call", "*"].map((preset) => ({ ...NIGHTS.items[1], title: "Sign", preset })) };
  assert.equal((await f.submit(ada, alone)).status, 202);
  assert.equal((await f.submit(ada, { ...BUILT_IN_ONLY, summary: "" })).status, 202);
  assert.equal((await f.submit(ada, { ...BUILT_IN_ONLY, license: null })).status, 202, "nothing in it to license");
});

test("a shared shader is plain Metal: no includes by any spelling, no image, no capture", () => {
  const bytes = (text) => new TextEncoder().encode(text);
  assert.equal(metalSource(bytes(SIGN)), SIGN);
  assert.ok(metalSource(bytes("#define A 1\n#if A\n#endif\n#pragma mark - x\n// lerp-data: clock\n// lerp-data: imagery-free\n")));
  for (const text of ["#include <metal_stdlib>", "  #  include \"/etc/passwd\"", "#\\\ninclude <x>", "#inc\\  \r\nlude <x>", "%:include <x>", "??=include <x>",
    "#/**/include <x>", "#import <x>", "#inc??/\nlude <x>", "#include_next <x>", "#if __has_include(<x>)", "_Prag\\\nma(\"x\")", "_Pragma(\"x\")",
    "constant char* a = \"/*\";\n#include <x>\n// */", "#\x85include <x>", "#\u180einclude <x>", "#\u00a0\u200binclude <x>"]) {
    assert.throws(() => metalSource(bytes(text)), /cannot use/, text);
  }
  for (const text of ["// lerp-data: image:photo", "  //LERP-DATA: splat:orbit:owl", "x\r// lerp-data: image:a", "//\u200blerp-data: image:a"]) assert.throws(() => metalSource(bytes(text)), /image or a capture/, text);
  assert.throws(() => metalSource(bytes("a\0b")), /NUL/);
  assert.throws(() => metalSource(Uint8Array.of(0xff, 0xfe)), /UTF-8/);
  assert.throws(() => metalSource(new Uint8Array(512 * 1024 + 1).fill(32)), /512 KiB/);
  const started = performance.now();
  for (const unit of ["#", "# ", "#/*", "\n", " ", "\\ ", "// lerp-preset: ", "lerp-data: "]) {
    try { metalSource(bytes(unit.repeat(Math.floor(512 * 1024 / unit.length)))); } catch { /* Only the time matters. */ }
  }
  assert.ok(performance.now() - started < 2000, "a hostile file must not stall the Worker");
  assert.deepEqual(jpegSize(jpeg(640, 960)), { width: 640, height: 960 });
});

test("bytes an approved listing already serves need no second upload; pending ones do", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  assert.equal((await f.submit(ada, NIGHTS)).status, 202);
  await refused(await f.submit(bob, { ...NIGHTS, uploads: {} }), 400, /Missing upload/);
  assert.equal((await f.review(`${ID}@1`, "approve")).status, 200);
  await f.approve(bob, { ...NIGHTS, uploads: {} });
  await refused(await f.submit(bob, { ...NIGHTS, uploads: {}, items: [{ ...NIGHTS.items[1], preset: "Blue" }] }), 422);
  // One listing being withdrawn does not take the file from the other.
  assert.equal((await f.revoke(ID)).status, 200);
  assert.equal((await f.call(blobPath(digest(SIGN)))).status, 200);
  assert.equal((await f.call("/c/bob/neon-nights")).status, 200);
});

test("top is the Wilson lower bound, then favorites, then installs; new is first approval", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  const add = async (slug) => f.approve(ada, { ...BUILT_IN_ONLY, slug, title: slug });
  const order = ["loved", "liked", "fresh-installed", "one-like", "mixed", "favored", "plain", "hated"];
  for (const slug of order) await add(slug);
  const set = (slug, likes, dislikes, favorites = 0, installs = 0) => f.sqlite
    .prepare("UPDATE listings SET likes = ?, dislikes = ?, favorites = ?, installs = ? WHERE slug = ?").run(likes, dislikes, favorites, installs, slug);
  set("loved", 200, 10); set("liked", 20, 1); set("one-like", 1, 0, 0, 0); set("mixed", 50, 200);
  set("favored", 0, 0, 3, 0); set("fresh-installed", 0, 0, 0, 5); set("hated", 0, 30);
  const wilson = (likes, dislikes, z = 1.96) => {
    const n = likes + dislikes, p = likes / n;
    return (p + z * z / (2 * n) - z * Math.sqrt((p * (1 - p) + z * z / (4 * n)) / n)) / (1 + z * z / n);
  };
  for (const [slug, likes, dislikes] of [["loved", 200, 10], ["liked", 20, 1], ["one-like", 1, 0], ["mixed", 50, 200]]) {
    const { score } = f.sqlite.prepare("SELECT score FROM listings WHERE slug = ?").get(slug);
    assert.ok(Math.abs(score - wilson(likes, dislikes)) < 1e-6, `${slug} ${score}`);
  }
  const top = (await f.ids("sort=top")).map((id) => id.split("/")[2]);
  assert.deepEqual(top, ["loved", "liked", "one-like", "mixed", "favored", "fresh-installed", "plain", "hated"]);
  await new Promise((done) => setTimeout(done, 2));
  await f.approve(ada, { ...BUILT_IN_ONLY, slug: "loved", title: "loved again" });
  await add("latest");
  const fresh = (await f.ids("sort=new")).map((id) => id.split("/")[2]);
  assert.equal(fresh[0], "latest");
  assert.ok(fresh.indexOf("loved") > 1, "an update does not make a listing new again");
  await refused(await f.call("/api/v1/listings?sort=dislikes"), 400);
  await refused(await f.call("/api/v1/listings?sort=constructor"), 400);
  await refused(await f.call("/api/v1/listings?kind=shelf"), 400);
});

test("a cursor survives listings arriving, leaving and being voted on between pages", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  await f.approve(ada, BUILT_IN_ONLY);
  const { account_id } = f.sqlite.prepare("SELECT account_id FROM listings WHERE id = ?").get(ID);
  f.sqlite.exec("DELETE FROM listing_versions WHERE listing_id = '" + ID + "'; DELETE FROM listings WHERE id = '" + ID + "'");
  const plant = (slug, likes, minute) => {
    const at = `2026-01-01T00:${String(minute).padStart(2, "0")}:00.000Z`;
    f.sqlite.prepare("INSERT INTO listings (id, kind, owner, slug, account_id, version, approved_at, updated_at, likes) VALUES (?, 'collection', 'ada', ?, ?, 1, ?, ?, ?)")
      .run(`collection/ada/${slug}`, slug, account_id, at, at, likes);
    f.sqlite.prepare("INSERT INTO listing_versions (listing_id, version, state, title, summary, items, created_at) VALUES (?, 1, 'approved', ?, '', '[]', ?)")
      .run(`collection/ada/${slug}`, slug, at);
  };
  const slugs = Array.from({ length: 75 }, (_, i) => `set-${String(i).padStart(2, "0")}`);
  // Groups of five share every sort value, so only the id separates them.
  slugs.forEach((slug, i) => plant(slug, 100 - Math.floor(i / 5), Math.floor(i / 5)));
  for (const sort of ["top", "new"]) {
    const first = await f.read(`/api/v1/listings?sort=${sort}`);
    assert.equal(first.listings.length, 30);
    const seen = first.listings.map((entry) => entry.slug);
    plant(`late-${sort}`, 100, 59);
    f.sqlite.prepare("INSERT INTO revocations (target, reason) VALUES (?, 'x')").run(`collection/ada/${seen.at(-1)}`);
    f.sqlite.prepare("UPDATE listings SET installs = installs + 1 WHERE slug IN (SELECT value FROM json_each(?))").run(JSON.stringify(seen.slice(0, 3)));
    for (let { next } = first; next;) {
      const page = await f.read(`/api/v1/listings?sort=${sort}&cursor=${next}`);
      seen.push(...page.listings.map((entry) => entry.slug));
      next = page.next;
    }
    assert.equal(new Set(seen).size, seen.length, "nothing twice");
    const gone = f.sqlite.prepare("SELECT target FROM revocations").all().length - 1;
    assert.equal(seen.filter((slug) => slug.startsWith("set-")).length, 75 - gone, "nothing missed");
    await refused(await f.call(`/api/v1/listings?sort=${sort === "top" ? "new" : "top"}&cursor=${first.next}`), 400, /cursor/);
  }
  for (const cursor of ["x", "W10", btoa("[\"top\",{},1,1,1]"), btoa("null")]) await refused(await f.call(`/api/v1/listings?cursor=${cursor}`), 400, /cursor/);
  const html = await (await f.call("/collections")).text();
  const more = html.match(/href="(\/collections\?cursor=[^"]+)"/)[1];
  assert.equal((await f.call(more)).headers.get("X-Robots-Tag"), "noindex, nofollow");
});

test("revoking a listing or a file removes it from lists, pages and blobs, for good", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  await f.approve(ada, NIGHTS);
  const lamp = `${SIGN}// lamp\n`;
  const single = { ...NIGHTS, kind: "screensaver", slug: "lamp", title: "Lamp", poster: null, uploads: upload(lamp),
    items: [{ title: "Lamp", shader: "lamp", preset: "*", source: digest(lamp) }] };
  await f.approve(ada, single);
  assert.equal((await f.call("/api/v1/reports", { body: { target: ID, reason: "Mine, not theirs" } })).status, 202);
  const [report] = (await (await f.admin("/api/v1/admin/reports")).json()).reports;
  assert.deepEqual([report.target, report.reason], [ID, "Mine, not theirs"]);
  await refused(await ada("/api/v1/admin/revocations", { body: { target: ID, reason: "x" } }), 401);
  assert.equal((await f.submit(ada, { ...NIGHTS, title: "Neon Again" })).status, 202);
  assert.equal((await f.revoke(ID)).status, 200);
  assert.deepEqual(await f.queue(), []);
  await refused(await f.review(`${ID}@2`, "approve"), 410);
  assert.deepEqual((await (await f.admin("/api/v1/admin/reports")).json()).reports, []);
  assert.equal((await f.revoke(`blob:sha256:${digest(lamp)}`)).status, 200);
  for (const path of [`/api/v1/listings/${ID}`, "/c/ada/neon-nights", blobPath(digest(SIGN)), blobPath(digest(POSTER)),
    "/api/v1/listings/screensaver/ada/lamp", "/s/ada/lamp", blobPath(digest(lamp))]) {
    assert.equal((await f.call(path)).status, 410, path);
  }
  assert.deepEqual(await f.ids(""), []);
  assert.doesNotMatch(await (await f.call("/collections")).text(), /Neon/);
  assert.doesNotMatch(await (await f.call("/sitemap.xml")).text(), /ada/);
  await refused(await f.opine(bob, ID, 1), 410);
  assert.deepEqual((await (await ada("/api/v1/me/listings")).json()).listings.map((entry) => [entry.state, entry.reason, entry.live]),
    [["rejected", "Withdrawn", false], ["rejected", "Withdrawn", false]]);
  await refused(await f.submit(ada, NIGHTS), 410);
  await refused(await f.submit(bob, { ...single, slug: "copy" }), 410);
  await refused(await f.admin("/api/v1/admin/revocations", { body: { target: "collection/ada/nothing", reason: "x" } }), 404);

  // A file withdrawn while its listing waits cannot be approved into view.
  const late = `${SIGN}// late\n`;
  assert.equal((await f.submit(bob, { ...single, slug: "late", uploads: upload(late), items: [{ ...single.items[0], source: digest(late) }] })).status, 202);
  assert.equal((await f.revoke(`blob:sha256:${digest(late)}`)).status, 200);
  assert.equal((await f.call(blobPath(digest(late)))).status, 410);
  const held = kept(f);
  await refused(await f.review("screensaver/bob/late@1", "approve", { card: CARD.toString("base64") }), 410);
  assert.deepEqual(kept(f), held, "nor does the card made for it stay");
  assert.equal((await f.review("screensaver/bob/late@1", "reject", { reason: "Withdrawn" })).status, 200);
});

test("one account can only keep so many submissions waiting", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  for (let i = 0; i < 10; i++) assert.equal((await f.submit(ada, { ...BUILT_IN_ONLY, slug: `set-${i}` })).status, 202);
  await refused(await f.submit(ada, { ...BUILT_IN_ONLY, slug: "one-more" }), 429);
  assert.equal((await f.submit(ada, { ...BUILT_IN_ONLY, slug: "set-3", title: "Again" })).status, 202);
  let calls = 0;
  f.env.PUBLISH_LIMIT = { limit: () => ({ success: calls++ < 1 }) };
  assert.equal((await f.submit(ada, { ...BUILT_IN_ONLY, slug: "set-4" })).status, 202);
  await refused(await f.submit(ada, { ...BUILT_IN_ONLY, slug: "set-4" }), 429);
});

// Every version's own poster, so that every version has bytes of its own.
const poster = (salt) => { const bytes = jpeg(640, 960, salt); return { poster: digest(bytes), uploads: upload(SIGN, bytes) }; };
const kept = (f) => [...f.contents.keys()].sort();
const listed = (f) => f.sqlite.prepare("SELECT sha256 FROM blobs ORDER BY sha256").all().map((row) => row.sha256);

test("a submission that is replaced or rejected leaves no bytes behind", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  const before = kept(f);
  for (let i = 0; i < 40; i++) assert.equal((await f.submit(ada, { ...NIGHTS, ...poster(100 + i) })).status, 202);
  const waiting = [...before, digest(SIGN), poster(139).poster].sort();
  assert.deepEqual(kept(f), waiting, "only the version that waits");
  assert.deepEqual(listed(f), waiting);
  assert.equal((await f.queue()).length, 1);

  // Bob's names the same shader, so it outlasts hers; and then nobody's does.
  const his = { ...NIGHTS, ...poster(200) };
  assert.equal((await f.submit(bob, his)).status, 202);
  assert.equal((await f.review(`${ID}@40`, "reject", { reason: "No" })).status, 200);
  assert.deepEqual(kept(f), [...before, digest(SIGN), his.poster].sort());
  assert.equal(await (await f.admin(`/api/v1/admin/blobs/${digest(SIGN)}`)).text(), SIGN);
  assert.equal((await f.review("collection/bob/neon-nights@1", "reject", { reason: "No" })).status, 200);
  assert.deepEqual(kept(f), before);
  assert.deepEqual(listed(f), before);
  assert.equal((await f.review("collection/bob/neon-nights@1", "reject", { reason: "No" })).status, 409);

  // What is on show stays, and so does a file an update has in common with it.
  await f.approve(ada, NIGHTS);
  assert.equal((await f.submit(ada, { ...NIGHTS, ...poster(300) })).status, 202);
  assert.equal((await f.submit(ada, { ...NIGHTS, title: "Again", uploads: {} })).status, 202);
  assert.deepEqual(kept(f), [...before, digest(SIGN), digest(POSTER)].sort());
  assert.equal((await f.call(blobPath(digest(SIGN)))).status, 200);
  // As does one a postcard is made of.
  const lamp = `${SIGN}// lamp\n`;
  assert.equal((await f.submit(bob, { ...BUILT_IN_ONLY, slug: "lamp", items: [{ ...look(), shader: "lamp", preset: null, source: digest(lamp) }], uploads: upload(lamp) })).status, 202);
  f.sqlite.exec(`INSERT INTO artists (id, verified_email, name) VALUES ('b', 'b@example.com', 'B');
    INSERT INTO artifacts (id, kind, artist_id, approval, listing, title) VALUES ('${"a".repeat(64)}', 'piece', 'b', 'pending', 'private', 'Lamp');
    INSERT INTO revisions (id, canonical_json) VALUES ('${"a".repeat(64)}', '{}');
    INSERT INTO revision_blobs (artifact_id, sha256, role, content_type) VALUES ('${"a".repeat(64)}', '${digest(lamp)}', 'source', 'text/plain')`);
  assert.equal((await f.review("collection/bob/lamp@1", "reject", { reason: "No" })).status, 200);
  assert.ok(f.contents.has(digest(lamp)));
});

test("a file sent again while it is being deleted is there afterwards", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  const { head, delete: remove } = f.env.MEDIA;
  // Bob's arrives when her rows are gone and her bytes are not.
  assert.equal((await f.submit(ada, NIGHTS)).status, 202);
  f.env.MEDIA.delete = async (ids) => {
    f.env.MEDIA.delete = remove;
    assert.equal((await f.submit(bob, NIGHTS)).status, 202);
    remove(ids);
  };
  assert.equal((await f.review(`${ID}@1`, "reject", { reason: "No" })).status, 200);
  assert.ok(f.contents.has(digest(SIGN)) && f.contents.has(digest(POSTER)));

  // Hers finds his bytes there, and then they go.
  f.env.MEDIA.head = async (id) => {
    f.env.MEDIA.head = head;
    const found = head(id);
    assert.equal((await f.review("collection/bob/neon-nights@1", "reject", { reason: "No" })).status, 200);
    assert.ok(!f.contents.has(id));
    return found;
  };
  assert.equal((await f.submit(ada, NIGHTS)).status, 202);
  assert.ok(f.contents.has(digest(SIGN)) && f.contents.has(digest(POSTER)));
  assert.deepEqual(kept(f), listed(f));
});

test("an account can only send so much in a day, the same listing again included", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  for (let i = 0; i < 50; i++) assert.equal((await f.submit(ada, BUILT_IN_ONLY)).status, 202);
  await refused(await f.submit(ada, BUILT_IN_ONLY), 429, /today/);
  assert.equal((await f.submit(bob, BUILT_IN_ONLY)).status, 202);
  f.sqlite.exec("UPDATE listing_versions SET created_at = '2026-01-01T00:00:00.000Z'");
  assert.equal((await f.submit(ada, BUILT_IN_ONLY)).status, 202);
});

test("the queue comes in pages, oldest first, and one handle can be shut out of it", async (t) => {
  const f = platform(t);
  const users = await Promise.all(Array.from({ length: 6 }, (_, i) => f.account(`user-${i}`)));
  for (const user of users) for (let i = 0; i < 10; i++) assert.equal((await f.submit(user, { ...BUILT_IN_ONLY, slug: `set-${i}` })).status, 202);
  const page = async (query = "") => (await f.admin(`/api/v1/admin/queue${query}`)).json();
  const first = await page(), rest = await page(`?cursor=${first.next}`);
  assert.deepEqual([first.queue.length, first.waiting, rest.queue.length, rest.next], [50, 60, 10, null]);
  assert.deepEqual(Object.keys(first.queue[0]), ["target", "id", "live", "title", "items", "sources", "submittedAt"]);
  assert.deepEqual([first.queue[0].items, first.queue[0].sources], [1, 0]);
  const all = [...first.queue, ...rest.queue];
  assert.equal(new Set(all.map((entry) => entry.target)).size, 60);
  assert.deepEqual(all, [...all].sort((a, b) => a.submittedAt < b.submittedAt ? -1 : a.submittedAt > b.submittedAt ? 1 : a.id < b.id ? -1 : 1));
  assert.deepEqual((await page("?owner=user-3")).queue.map((entry) => entry.id).sort(), Array.from({ length: 10 }, (_, i) => `collection/user-3/set-${i}`));
  await refused(await f.admin("/api/v1/admin/queue?cursor=nonsense"), 400);
  await refused(await f.call("/api/v1/listings?sort=queue"), 400);
  await refused(await f.admin("/api/v1/admin/queue?target=collection/user-3/set-1@9"), 404, /not waiting/);

  const { origin, server } = await listen(f);
  t.after(() => server.close());
  const run = async (...args) => (await promisify(execFile)(process.execPath, [fileURLToPath(new URL("../scripts/review.mjs", import.meta.url)), ...args],
    { env: { ...process.env, LERP_ORIGIN: origin, LERP_ADMIN_TOKEN: SECRET } })).stdout;
  assert.match(await run(), /\n60 waiting\n$/);
  assert.match(await run("list", "user-3"), /\n10 waiting\n$/);
  assert.match(await run("block", "user-3", "Not", "again"), /10 rejected/);
  assert.equal((await page()).waiting, 50);
  assert.equal((await (await users[3]("/api/v1/me/listings")).json()).listings[0].reason, "Not again");
  await refused(await f.submit(users[3], BUILT_IN_ONLY), 403);
  assert.equal((await f.opine(users[3], "collection/lerping/scenes", 1)).status, 200);
  await run("unblock", "user-3");
  assert.equal((await f.submit(users[3], BUILT_IN_ONLY)).status, 202);
  await assert.rejects(run("block", "nobody", "x"), /Nobody has that handle/);

  // Full, for everyone; but what is already in it can still be corrected.
  f.sqlite.exec(`WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 449)
    INSERT INTO listings (id, kind, owner, slug, account_id) SELECT 'collection/flood/s-' || i, 'collection', 'flood', 's-' || i, (SELECT id FROM accounts WHERE handle = 'user-0') FROM n;
    INSERT INTO listing_versions (listing_id, version, state, title, summary, items, created_at) SELECT id, 1, 'pending', 'x', '', '[]', '2026-01-01' FROM listings WHERE owner = 'flood'`);
  await refused(await f.submit(users[3], { ...BUILT_IN_ONLY, slug: "one-more" }), 429, /full/);
  assert.equal((await f.submit(users[3], BUILT_IN_ONLY)).status, 202);
});

test("a community screensaver installs like a collection, and shares its name with none of its author's", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada"), bob = await f.account("bob");
  const single = { ...NIGHTS, kind: "screensaver", items: [NIGHTS.items[1]] };
  await f.approve(ada, { ...single, slug: "sign" });
  const counted = await bob("/api/v1/installs/screensaver/ada/sign", { method: "POST" });
  assert.deepEqual([counted.status, await counted.json()], [200, { ...COUNTS, installs: 1 }]);
  assert.equal((await f.read("/api/v1/listings/screensaver/ada/sign")).counts.installs, 1);

  await refused(await f.submit(ada, { ...NIGHTS, slug: "sign" }), 409, /already have a screensaver called sign/);
  assert.equal((await f.submit(ada, NIGHTS)).status, 202);
  await refused(await f.submit(ada, single), 409, /already have a collection called neon-nights/);
  assert.equal((await f.submit(bob, single)).status, 202, "somebody else's is another name");
  assert.throws(() => f.sqlite.exec("INSERT INTO listings (id, kind, owner, slug, account_id) SELECT 'screensaver/ada/neon-nights', 'screensaver', 'ada', 'neon-nights', id FROM accounts LIMIT 1"), /constraint/);
});

test("seeding twice changes nothing; seeding a change keeps votes and retires what is gone", async (t) => {
  const f = platform(t, { seeded: false });
  const seed = seedOf();
  assert.deepEqual(seed.skipped, []);
  f.apply(seed);
  const ada = await f.account("ada");
  const id = "collection/lerping/scenes", dump = () => JSON.stringify(["listings", "listing_versions", "listing_blobs", "catalogue", "blobs", "opinions"]
    .map((table) => f.sqlite.prepare(`SELECT * FROM ${table}`).all()));
  await f.opine(ada, id, 1, true);
  await f.opine(ada, "collection/lerping/fractals", -1);
  const before = dump();
  await new Promise((done) => setTimeout(done, 2));
  f.apply(seedOf());
  assert.equal(dump(), before);
  const listing = await f.read(`/api/v1/listings/${id}`);
  assert.deepEqual([listing.builtIn, listing.version, listing.poster, listing.owner], [true, 1, null, "lerping"]);
  assert.deepEqual(listing.items, [{ title: "Water", shader: "water", preset: "*", source: null }, { title: "Overworld", shader: "overworld", preset: "*", source: null }]);
  assert.equal((await f.read("/api/v1/listings/screensaver/lerping/water")).poster, blobPath(digest(WATER)));
  assert.equal((await f.call(blobPath(digest(WATER)))).status, 200);
  assert.deepEqual(await f.ids(""), [], "built-in listings are not community listings");

  const changed = structuredClone(SHIPPED);
  changed.collections = changed.collections.slice(1);
  changed.collections[0].summary = "Somewhere else.";
  changed.screensavers = changed.screensavers.slice(0, 2);
  f.apply(seedOf(changed, { water: WATER, scenes: jpeg(640, 960, 7) }));
  const after = await f.read(`/api/v1/listings/${id}`);
  assert.deepEqual([after.version, after.summary, after.poster, after.counts], [2, "Somewhere else.", blobPath(digest(jpeg(640, 960, 7))), { likes: 1, favorites: 1, installs: 0 }]);
  assert.equal((await f.call("/c/lerping/fractals")).status, 404);
  await refused(await f.submit(ada, { ...BUILT_IN_ONLY, items: [look({ shader: "mandelbulb", preset: null })] }), 422);
  f.apply(seedOf());
  assert.equal((await f.call("/c/lerping/fractals")).status, 200);
  assert.equal(f.sqlite.prepare("SELECT dislikes FROM listings WHERE id = 'collection/lerping/fractals'").get().dislikes, 1);
});

test("the seed refuses what it cannot place and never uploads what is not ours", () => {
  const change = (edit) => { const input = structuredClone(SHIPPED); edit(input); return () => seedOf(input); };
  assert.throws(change((x) => { x.collections[0].id = "collection/ada/fractals"; }), /Not a built-in/);
  assert.throws(change((x) => { x.collections[0].id = "screensaver/lerping/fractals"; }), /Not a built-in/);
  assert.throws(change((x) => { x.collections[0].tier = "bonus"; }), /unknown tier/);
  assert.throws(change((x) => { x.collections[0].shaders.push("gone"); }), /No screensaver called gone/);
  assert.throws(change((x) => { x.screensavers[0].collection = "lerping/nowhere"; }), /not listed/);
  assert.throws(change((x) => { x.screensavers[0].title = "a\u202e"; }), /needs a title/);
  assert.throws(() => seedOf(SHIPPED, { water: jpeg(960, 640) }), /2:3/);
  const seed = seedOf(SHIPPED, { water: WATER, overworld: jpeg(640, 960, 8) });
  assert.deepEqual(seed.skipped, ["overworld.jpg: not ours"]);
  assert.ok(!seed.blobs.has(digest(jpeg(640, 960, 8))) && !seed.sql.includes(digest(jpeg(640, 960, 8))));
  assert.ok(seed.sql.includes("'Bulb by Daniel'"));
  assert.match(barred("overworld"), /Minecraft/);
  assert.match(barred("depth-window"), /own pictures/);
  for (const shader of ["splat-rose", "splat-milano-apartment", "splat-coke-can"]) assert.match(barred(shader), /not licensed/);
  for (const shader of ["water", "splat-castle", "splat-sefer-torah"]) assert.equal(barred(shader), null);
  assert.equal(credit("splat-castle"), "Castle by ethan3111 (Ethan), CC BY 4.0");
  assert.equal(credit("splat-nuo-mask"), "Nuo mask by yichen1 (Yichen)");
  assert.equal(credit("simready-spill"), "SimReady objects by NVIDIA, CC BY 4.0");
  assert.equal(credit("water"), "");
});

const scripts = (html) => [...html.matchAll(/<script[^>]*>/g)].map(String);
test("a shared page unfurls, opens in the app, and survives hostile text", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  const evil = `"><script>alert(1)</script>&'`;
  await f.approve(ada, { ...NIGHTS, title: evil, summary: `${evil} "$&"`, items: [look({ title: evil }), { ...NIGHTS.items[1], title: evil }] }, { card: CARD.toString("base64") });
  const response = await f.call("/c/ada/neon-nights");
  const html = await response.text();
  assert.equal(response.status, 200);
  assert.deepEqual(scripts(html), ['<script defer src="/close.js" data-up="/collections">', '<script defer src="/open.js">']);
  assert.ok(html.includes("&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;&amp;&#39;"));
  assert.match(response.headers.get("Content-Security-Policy"), /default-src 'none'/);
  const meta = (name) => html.match(new RegExp(`<meta (?:property|name)="${name}" content="([^"]*)">`))?.[1];
  const url = `${ORIGIN}/c/ada/neon-nights`;
  assert.equal(meta("og:url"), url);
  assert.ok(html.includes(`<link rel="canonical" href="${url}">`));
  assert.equal(meta("og:image"), ORIGIN + blobPath(digest(CARD)));
  assert.deepEqual([meta("og:image:width"), meta("og:image:height"), meta("og:image:type"), meta("twitter:card")], ["1200", "630", "image/jpeg", "summary_large_image"]);
  assert.match(meta("og:description"), /2 screensavers for Mac by ada\.$/);
  const card = await f.call(blobPath(digest(CARD)));
  assert.deepEqual([card.status, card.headers.get("Content-Type"), card.headers.get("X-Robots-Tag")], [200, "image/jpeg", null]);
  assert.equal(html.match(/class="button primary"/g).length, 1);
  // One button. Where to get the app shows once it has been pressed.
  assert.deepEqual(html.match(/<div class="actions">.*?<\/div>/s)[0].match(/<a [^>]*>/g), [`<a class="button primary" href="lerp://collection/ada/neon-nights" data-open>`]);
  assert.match(html, /id="unopened" hidden>[^<]*<a href="\/#get">Get the app/);
  assert.equal((await f.call("/open.js")).status, 200);
  assert.ok(html.includes(`By <a href="/by/ada">ada</a>`));
  assert.ok(html.includes(`<li><a href="/s/lerping/water"><span class="art"><img class="poster"`));
  assert.match(html, /<ul class="names" aria-label="Screensavers"><li>&quot;&gt;&lt;script/);

  // Reported from the page itself, which has no script to send JSON with.
  assert.equal(response.headers.get("Referrer-Policy"), "same-origin");
  const sent = await f.call("/api/v1/reports", { method: "POST", body: new URLSearchParams({ target: ID, reason: "Not\r\ntheirs" }), headers: { Origin: ORIGIN } });
  assert.equal(sent.status, 202);
  assert.match(await sent.text(), /<h1>Report sent<\/h1>/);
  assert.equal(f.sqlite.prepare("SELECT reason FROM reports").get().reason, "Not theirs");
  await refused(await f.call("/api/v1/reports", { method: "POST", body: new URLSearchParams({ target: ID, reason: "x" }), headers: { Origin: "null" } }), 403);
});

test("built-in pages, the collections page, robots and the sitemap list only what is public", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  await f.approve(ada, BUILT_IN_ONLY);
  await f.submit(ada, { ...BUILT_IN_ONLY, slug: "waiting", title: "Waiting" });
  const list = await (await f.call("/collections")).text();
  const at = ["/c/lerping/scenes", "/c/lerping/fractals", "/c/ada/neon-nights"].map((path) => list.indexOf(`href="${path}"`));
  assert.ok(at.every((i) => i > 0) && at[0] < at[1] && at[1] < at[2], "recommended, extras, then community");
  assert.doesNotMatch(list, /Waiting|<script/);
  assert.ok(list.includes(`property="og:image" content="${ORIGIN}/images/social.jpg"`));
  assert.ok(existsSync(new URL("../../docs/images/social.jpg", import.meta.url)));
  const screensaver = await (await f.call("/s/lerping/water")).text();
  assert.ok(screensaver.includes("lerp://screensaver/lerping/water") && screensaver.includes("<li>It&#39;s Late</li>"));
  assert.ok(screensaver.includes(`<a href="/c/lerping/scenes">Scenes</a>`) && !screensaver.includes("Report"));
  // Neither has a picture of its own, so both show the first work that does.
  for (const path of ["/c/lerping/scenes", "/c/ada/neon-nights"]) assert.ok((await (await f.call(path)).text()).includes(`class="poster" src="${blobPath(digest(WATER))}" alt="Bright lines of light rippling`));
  const robots = await f.call("/robots.txt");
  assert.match(robots.headers.get("Content-Type"), /^text\/plain/);
  assert.match(await robots.text(), new RegExp(`Sitemap: ${ORIGIN}/sitemap.xml`));
  const xml = await (await f.call("/sitemap.xml")).text();
  assert.deepEqual([...xml.matchAll(/<loc>([^<]*)<\/loc>/g)].map((m) => m[1].slice(ORIGIN.length)).sort(),
    ["/", "/by/ada", "/by/lerping", "/c/ada/neon-nights", "/c/lerping/fractals", "/c/lerping/scenes", "/collections", "/s/lerping/mandelbulb", "/s/lerping/overworld", "/s/lerping/water", "/screensavers"]);
  for (const path of ["/c/ada/waiting", "/c/ada/nothing", "/c/ADA/x", "/s/lerping/scenes", "/c/%3Cscript%3E/x"]) {
    const missing = await f.call(path);
    assert.deepEqual([missing.status, missing.headers.get("X-Robots-Tag")], [404, "noindex, nofollow"], path);
    assert.doesNotMatch(await missing.text(), /<script|og:image/);
  }
  assert.equal((await f.call("/c/lerping/scenes", { method: "HEAD" })).status, 200);
});

test("every built-in screensaver and collection says something, and no two say the same", () => {
  const repo = new URL("../../", import.meta.url);
  const shaders = readdirSync(new URL("Sources/Shaders/", repo)).filter((name) => name.endsWith(".metal")).map((name) => name.slice(0, -6));
  // The table of built-in collections: ("Fractals", .extra, "Endless detail, slowly explored.", [
  const declared = [...readFileSync(new URL("Sources/LerpCore/Collections.swift", repo), "utf8").matchAll(/^\s*\("([^"]+)", \.(?:recommended|extra), "/gm)].map((m) => m[1].toLowerCase());
  assert.ok(shaders.length > 100 && declared.length > 5, "read the source wrong");
  assert.deepEqual(Object.keys(about.screensavers).sort(), shaders.sort());
  assert.deepEqual(Object.keys(about.collections).sort(), declared.sort());
  const all = [...Object.entries(about.collections), ...Object.entries(about.screensavers)];
  for (const [slug, entry] of all) {
    const sentences = entry.about.split(/(?<=[.!?])\s+/);
    assert.ok(sentences.length >= 2 && sentences.every((said) => /[.!?]$/.test(said)), `${slug}: two sentences or more`);
    assert.ok(sentences[0].length <= 160, `${slug}: the first sentence is what a search result shows`);
    assert.doesNotMatch(entry.about + (entry.alt ?? ""), /[\u2013\u2014]|\s\s|^\s|\s$/, slug);
  }
  for (const texts of [all.map(([, entry]) => entry.about), all.map(([, entry]) => entry.about.split(/(?<=[.!?])\s/)[0]), all.map(([, entry]) => entry.alt).filter(Boolean)]) {
    assert.deepEqual(texts.filter((text, i) => texts.indexOf(text) !== i), []);
  }
  // What the download leaves out says so, and nothing else does.
  const why = { "drawn with Minecraft's textures": "minecraft", "capture not licensed for release": "capture" };
  for (const slug of shaders) assert.equal(about.screensavers[slug].note, why[barred(slug)], slug);
});

test("a page says what it shows: ours from about.json, anyone else's from its author", async (t) => {
  const f = platform(t), ada = await f.account("ada");
  await f.approve(ada, { ...BUILT_IN_ONLY, summary: "" });
  await f.approve(ada, { ...BUILT_IN_ONLY, kind: "screensaver", slug: "water", title: "Water", summary: "", items: [look({ title: "Water", preset: "*" })] });
  const page = async (path) => {
    const html = await (await f.call(path)).text();
    return { html, title: html.match(/<title>(.*?)<\/title>/)[1], description: html.match(/<meta name="description" content="(.*?)">/)?.[1] };
  };
  const water = await page("/s/lerping/water");
  assert.equal(water.title, "Water screensaver for Mac · Lerping@Home");
  assert.ok(about.screensavers.water.about.startsWith(water.description) && /\.$/.test(water.description));
  assert.ok(water.html.includes(about.screensavers.water.about.replaceAll("'", "&#39;")));
  assert.ok(water.html.includes(`alt="${about.screensavers.water.alt}"`));
  const overworld = await page("/s/lerping/overworld");
  assert.ok(overworld.html.includes(about.notes.minecraft) && !water.html.includes(about.notes.minecraft));
  const scenes = await page("/c/lerping/scenes");
  assert.equal(scenes.title, "Scenes: 2 screensavers for Mac · Lerping@Home");
  assert.ok(scenes.html.includes(about.collections.scenes.about.replaceAll("'", "&#39;")));
  assert.match((await page("/screensavers")).html, /Every screensaver here/);
  // A name one of ours has too brings none of its words along.
  const hers = await page("/s/ada/water");
  assert.equal(hers.title, "Water screensaver for Mac by ada · Lerping@Home");
  assert.equal(hers.description, "A screensaver for Mac by ada.");
  assert.ok(!hers.html.includes(about.screensavers.water.about) && !hers.html.includes("undefined"));
  const theirs = await page("/c/ada/neon-nights");
  assert.match(theirs.description, /for Mac by ada\.$/);
  assert.ok(!theirs.html.includes("undefined") && !theirs.html.includes('class="about"'));
});

test("an author's page has everything of theirs that is on show, and nothing else", async (t) => {
  const f = platform(t), ada = await f.account("ada"), bob = await f.account("bob");
  const links = (html) => [...html.matchAll(/<li><a href="([^"]*)"/g)].map((m) => m[1]);
  await f.submit(ada, BUILT_IN_ONLY);
  assert.equal((await f.call("/by/ada")).status, 404, "nobody is named before something of theirs is approved");
  await f.approve(ada, BUILT_IN_ONLY);
  await f.approve(ada, { ...BUILT_IN_ONLY, kind: "screensaver", slug: "deep-water", title: "Deep Water" });
  await f.submit(ada, { ...BUILT_IN_ONLY, slug: "waiting", title: "Waiting" });
  await f.approve(bob, { ...BUILT_IN_ONLY, slug: "his" });
  const html = await (await f.call("/by/ada")).text();
  assert.deepEqual(links(html), ["/c/ada/neon-nights", "/s/ada/deep-water"]);
  assert.match(html, /<h1>ada<\/h1>/);
  assert.match(html, /content="1 collection and 1 screensaver for Mac by ada\."/);
  assert.ok(html.includes(`<link rel="canonical" href="${ORIGIN}/by/ada">`));
  const ours = await (await f.call("/by/lerping")).text();
  assert.match(ours, /<h1>Lerping@Home<\/h1>/);
  assert.deepEqual(links(ours).toSorted(), ["/c/lerping/fractals", "/c/lerping/scenes", "/s/lerping/mandelbulb", "/s/lerping/overworld", "/s/lerping/water"]);
  for (const path of ["/by/nobody", "/by/ADA", "/by/"]) assert.equal((await f.call(path)).status, 404, path);
});

test("the homepage plays a clip for each collection, says which are extras, and shows the community's", async (t) => {
  const f = platform(t);
  const response = await f.call("/"), html = await response.text();
  assert.equal(response.status, 200);
  const at = ["<h2>Recommended</h2>", 'href="/c/lerping/scenes"', "<h2>Extras</h2>", 'href="/c/lerping/fractals"'].map((text) => html.indexOf(text));
  assert.ok(at.every((i) => i > 0) && at.toSorted((a, b) => a - b).join() === at.join(), String(at));
  // Only mandelbulb of what the clips show is in this catalogue, and its caption says whose it is.
  assert.ok(html.includes(`data-video="/clips/${clips.fractals.video}.mp4"`) && !html.includes(clips.scenes.video));
  assert.match(html, /<a href="\/s\/lerping\/mandelbulb">Bulb by Daniel<\/a>/);
  // It is on the poster it plays for, beside the button that pauses it.
  const [card] = html.match(/<li data-video[^>]*class="current">.*?<\/li>/);
  assert.match(card, /href="\/c\/lerping\/fractals"[\s\S]*<button hidden aria-label="Pause">[\s\S]*Bulb by Daniel/);
  assert.doesNotMatch(html, /From the community/);
  assert.deepEqual(scripts(html), ['<script type="module" src="/home.js">']);
  assert.match(response.headers.get("Content-Security-Policy"), /script-src 'self'/);
  for (const [, path] of html.matchAll(/(?:src|href)="(\/(?:images\/|home)[^"]*)"/g)) assert.equal((await f.call(path)).status, 200, path);

  await f.approve(await f.account("ada"), BUILT_IN_ONLY);
  assert.match(await (await f.call("/")).text(), /From the community[\s\S]*href="\/c\/ada\/neon-nights"/);
  // One button, the download. Trying it here and building it are links, and nothing is a command to paste.
  const get = html.slice(html.indexOf('id="get"'));
  for (const href of ["https://github.com/codyhxyz/lerping-at-home/releases/latest/download/LerpPlayground.dmg", "/screensavers?plays=browser", "https://github.com/codyhxyz/lerping-at-home#install"]) assert.ok(get.includes(`href="${href}"`), href);
  assert.deepEqual(get.match(/class="button[^>]*>[^<]*/g), ['class="button primary" href="https://github.com/codyhxyz/lerping-at-home/releases/latest/download/LerpPlayground.dmg">Download for Mac']);
  assert.doesNotMatch(html, /curl|Terminal|<pre>/);
  const moved = await f.call("/index.html");
  assert.deepEqual([moved.status, moved.headers.get("Location")], [301, "/"]);
  assert.equal((await f.call("/lerp-web/app.js")).status, 404);
});

const NEEDS_APP = /<span class="needs"[^>]*><svg.*?<\/svg><span>Needs the app<\/span>/;

test("what a browser can draw has a Play button; everything else says it needs the app", async (t) => {
  const f = platform(t), ada = await f.account("ada");
  const page = async (path) => { const response = await f.call(path); return { html: await response.text(), policy: response.headers.get("Content-Security-Policy") }; };
  const water = await page("/s/lerping/water");
  assert.ok(water.html.includes(`<button class="primary" hidden data-play="/play/${play.water.piece}.json" data-title="Water">Play</button>`));
  assert.ok(water.html.includes(`<script type="module" src="/play/player.js"></script>`));
  assert.match(water.policy, /script-src 'self'; connect-src 'self'; worker-src 'self'/);
  assert.doesNotMatch(water.html, NEEDS_APP);
  assert.equal((await f.call("/play/player.js")).status, 200);

  // Overworld has no poster, and mandelbulb no reason to be flagged beside it.
  const without = await page("/s/lerping/overworld");
  assert.doesNotMatch(without.html, /data-play/);
  assert.doesNotMatch(without.policy, /connect-src|worker-src/);

  // Escape goes up to the collection a screensaver is in.
  assert.deepEqual(scripts(without.html), ['<script defer src="/close.js" data-up="/c/lerping/scenes">', '<script defer src="/open.js">']);
  assert.match(without.policy, /script-src 'self'/);
  assert.equal((await f.call("/close.js")).status, 200);

  // One look of a shipped shader opens on that look. A shader of their own is for the app.
  await f.approve(ada, { ...BUILT_IN_ONLY, kind: "screensaver", slug: "deep-water", title: "Deep Water" });
  assert.match((await page("/s/ada/deep-water")).html, /data-look="Deep"/);
  await f.approve(ada, { ...NIGHTS, kind: "screensaver", slug: "my-water", title: "My Water", items: [{ ...NIGHTS.items[1], shader: "water" }] });
  const own = await page("/s/ada/my-water");
  assert.match(own.html, NEEDS_APP);
  assert.doesNotMatch(own.html, /data-play/);
  // A set is flagged when nothing in it plays.
  assert.doesNotMatch((await page("/c/lerping/scenes")).html.match(/<article.*?<\/article>/s)[0], NEEDS_APP);

  const found = async (query) => [...(await page(`/screensavers${query}`)).html.matchAll(/<li><a href="([^"]*)"/g)].map((m) => m[1]);
  assert.deepEqual(await found(""), ["/s/lerping/water", "/s/lerping/overworld", "/s/lerping/mandelbulb", "/s/ada/my-water", "/s/ada/deep-water"], "the app's by collection, then the community's");
  assert.deepEqual(await found("?plays=browser"), ["/s/lerping/water", "/s/lerping/mandelbulb", "/s/ada/deep-water"]);
  assert.deepEqual(await found("?q=it%27s+late"), ["/s/lerping/water"], "by the name of a look");
  assert.deepEqual(await found("?q=scenes&plays=browser"), ["/s/lerping/water"], "by collection, and only what plays");
  assert.deepEqual(await found("?q=daniel"), ["/s/lerping/mandelbulb"], "by whose it is");
  const nothing = await page(`/screensavers?q=${encodeURIComponent('"><script>')}`);
  assert.match(nothing.html, /Nothing found/);
  assert.ok(nothing.html.includes(`value="&quot;&gt;&lt;script&gt;"`) && !nothing.html.includes("<script"));
  assert.match(nothing.html, /noindex/);
  assert.match((await page("/screensavers")).html, new RegExp(`rel="canonical" href="${ORIGIN}/screensavers"`));
});

test("a poster in a grid plays its clip, and a page with none to play has no script for it", async (t) => {
  const f = platform(t), name = digest("water moves"), script = `<script type="module" src="/hover.js"></script>`;
  assert.ok(!(await (await f.call("/c/lerping/scenes")).text()).includes(script));
  hover[digest(WATER)] = name;
  t.after(() => { delete hover[digest(WATER)]; });
  for (const path of ["/c/lerping/scenes", "/collections", "/screensavers", "/by/lerping"]) {
    const response = await f.call(path), html = await response.text();
    assert.match(html, new RegExp(`<ul class="posters">[\\s\\S]*<img class="poster" src="${blobPath(digest(WATER))}"[^>]* data-clip="/clips/${name}\\.mp4"`), path);
    assert.ok(html.includes(script), path);
    assert.match(response.headers.get("Content-Security-Policy"), /media-src 'self';.*script-src 'self'/, path);
  }
  // Its own page shows one poster, which is nothing to choose between.
  assert.ok(!(await (await f.call("/s/lerping/water")).text()).includes(script));
  assert.equal((await f.call("/hover.js")).status, 200);
});

test("a clip answers ranges, and its path opens nothing else in the bucket", async (t) => {
  const f = platform(t), name = digest("clip"), secret = digest("secret");
  f.contents.set(`clips/${name}`, Buffer.from("a video"));
  f.contents.set(secret, Buffer.from("waiting for review"));
  const part = await f.call(`/clips/${name}.mp4`, { headers: { Range: "bytes=2-" } });
  assert.deepEqual([part.status, part.headers.get("Content-Type"), part.headers.get("Content-Range"), await part.text()], [206, "video/mp4", "bytes 2-6/7", "video"]);
  const whole = await f.call(`/clips/${name}.mp4`);
  assert.deepEqual([whole.status, whole.headers.get("Cache-Control")], [200, "public, max-age=31536000, immutable"]);
  assert.equal((await f.call(`/clips/${secret}.mp4`)).status, 404);
  f.contents.set(`play/${name}`, Buffer.from("{}"));
  const piece = await f.call(`/play/${name}.json`);
  assert.deepEqual([piece.status, piece.headers.get("Content-Type"), piece.headers.get("Cache-Control")], [200, "application/json", "public, max-age=31536000, immutable"]);
  f.contents.set(`ios/${name}`, Buffer.from("what the iPad app ships"));
  const pack = await f.call(`/ios/${name}.tar`);
  f.contents.set(`release/${name}`, Buffer.from("a capture the Mac app ships"));
  const [head, capture] = [await f.call(`/release/${name}.lsplat`, { method: "HEAD" }), await f.call(`/release/${name}.lsplat`)];
  assert.deepEqual([head.status, capture.status, await capture.text()], [200, 200, "a capture the Mac app ships"]);
  assert.deepEqual([pack.status, pack.headers.get("Content-Type")], [200, "application/x-tar"]);
  for (const path of [`/play/${secret}.lsplat`, `/clips/${secret}.json`, `/ios/${secret}.tar`, `/release/${secret}.lsplat`]) assert.equal((await f.call(path)).status, 404, path);
});

test("review.mjs works the queue from a terminal", async (t) => {
  const f = platform(t);
  const ada = await f.account("ada");
  const { origin, server } = await listen(f);
  t.after(() => server.close());
  const run = async (...args) => (await promisify(execFile)(process.execPath, [fileURLToPath(new URL("../scripts/review.mjs", import.meta.url)), ...args],
    { env: { ...process.env, LERP_ORIGIN: origin, LERP_ADMIN_TOKEN: SECRET } })).stdout;
  await f.submit(ada, NIGHTS);
  assert.match(await run(), /collection\/ada\/neon-nights@1 {2}Neon Nights {2}2 items, 1 new[\s\S]*1 waiting/);
  const shown = await run("show", `${ID}@1`);
  assert.match(shown, /Summary {2}Signs and rain/);
  const folder = shown.trim().split("\n").at(-1);
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  assert.equal(readFileSync(`${folder}/sign.metal`, "utf8"), SIGN);
  assert.deepEqual(readFileSync(`${folder}/poster.jpg`), POSTER);
  assert.match(await run("reject", `${ID}@1`, "Poster", "is", "not", "yours"), /Rejected/);
  assert.equal((await (await ada("/api/v1/me/listings")).json()).listings[0].reason, "Poster is not yours");
  await assert.rejects(run("approve", `${ID}@1`), /not waiting/);
  await assert.rejects(run("approve", ID), /Name the version too/);
  await assert.rejects(run("nonsense"), /usage/);
  await f.approve(ada, BUILT_IN_ONLY);
  await f.call("/api/v1/reports", { body: { target: ID, reason: "Copied" } });
  const [report] = (await (await f.admin("/api/v1/admin/reports")).json()).reports;
  assert.match(await run("reports"), new RegExp(`${report.id}[\\s\\S]*Copied\n1 open`));
  assert.match(await run("resolve", report.id), /Resolved/);
  assert.match(await run("reports"), /^0 open/);
  assert.match(await run("revoke", ID, "Copied"), /Revoked/);
  assert.equal((await f.call("/c/ada/neon-nights")).status, 410);
});

test("the preview card is a real 1200 by 630 JPEG", { skip: process.platform !== "darwin" && "sips is macOS only" }, async () => {
  const { makeCard } = await import("../scripts/card.mjs");
  const entry = { title: `Night "; print(1) 夜 ${"long ".repeat(20)}`, summary: "", owner: "ada", poster: null };
  const card = makeCard(entry);
  assert.deepEqual(jpegSize(card), { width: 1200, height: 630 });
  assert.equal(digest(makeCard(entry)), digest(card), "the same words draw the same bytes");
});
