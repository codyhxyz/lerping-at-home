#!/usr/bin/env node
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { makeCard } from "./card.mjs";

const USAGE = `usage: review.mjs [command]
  list [handle]               what is waiting, oldest first (the default)
  show <target>               its text and items; source and poster saved to a folder
  approve <target>
  reject <target> <reason>
  block <handle> <reason>     turn down all that is waiting from them, and take no more
  unblock <handle>
  reports                     open reports
  resolve <report id>
  revoke <listing id | blob:sha256:hex | piece:sha256:hex> <reason>

LERP_ORIGIN is the platform, LERP_ADMIN_TOKEN its admin token.`;

const { LERP_ORIGIN: origin, LERP_ADMIN_TOKEN: token } = process.env;
function stop(message) { console.error(message); process.exit(1); }

// The server refuses control characters, but this prints strangers' text to a
// terminal, which would obey them.
const safe = (value) => String(value).replace(/[\p{Cc}\p{Bidi_C}]/gu, "\uFFFD");
const print = (line = "") => console.log(line);

async function call(path, body) {
  const response = await fetch(new URL(path, origin), {
    method: body ? "POST" : "GET", redirect: "error",
    headers: { Authorization: `Bearer ${token}`, ...(body && { "Content-Type": "application/json" }) },
    body: body && JSON.stringify(body),
  });
  if (!response.ok) stop(`${response.status} ${safe((await response.json().catch(() => ({ error: response.statusText }))).error)}`);
  return response;
}
const getJSON = async (path) => (await call(path)).json();
const bytes = async (digest) => Buffer.from(await (await call(`/api/v1/admin/blobs/${digest}`)).arrayBuffer());
const find = (target) => getJSON(`/api/v1/admin/queue?${new URLSearchParams({ target })}`);
async function* waiting(owner) {
  let cursor;
  do {
    const { queue, next } = await getJSON(`/api/v1/admin/queue?${new URLSearchParams({ ...(owner && { owner }), ...(cursor && { cursor }) })}`);
    yield* queue;
    cursor = next;
  } while (cursor);
}
const reject = (target, reason) => call("/api/v1/admin/reviews", { target, decision: "reject", reason });

const commands = {
  async list(handle) {
    let count = 0;
    for await (const entry of waiting(handle)) {
      print(`${entry.target}  ${safe(entry.title)}  ${entry.items} items, ${entry.sources} new` +
        `${entry.live ? `, replaces version ${entry.live}` : ""}  ${entry.submittedAt}`);
      count += 1;
    }
    print(`${count} waiting`);
  },
  async show(target) {
    const entry = await find(target);
    print(`${entry.target}${entry.live ? `  (version ${entry.live} is live)` : ""}`);
    print(`Title    ${safe(entry.title)}\nSummary  ${safe(entry.summary)}\nLicense  ${safe(entry.license ?? "none")}\n`);
    for (const { title, shader, preset, source } of entry.items) {
      print(`  ${source ? "new     " : "built in"}  ${shader}${preset ? `/${safe(preset)}` : ""}  ${safe(title)}`);
    }
    const folder = mkdtempSync(join(tmpdir(), `lerping-${entry.owner}.${entry.slug}-`));
    for (const digest of entry.sources) {
      const { shader } = entry.items.find((item) => item.source === digest);
      writeFileSync(join(folder, `${shader}.metal`), await bytes(digest));
    }
    if (entry.poster) writeFileSync(join(folder, "poster.jpg"), await bytes(entry.poster));
    print(`\n${folder}`);
  },
  async approve(target) {
    const { title, summary, owner, cover } = await find(target);
    const card = makeCard({ title, summary, owner, poster: cover && await bytes(cover) });
    const { id } = await (await call("/api/v1/admin/reviews", { target, decision: "approve", card: card.toString("base64") })).json();
    const [kind, , slug] = id.split("/");
    print(`Approved. ${new URL(`/${kind === "collection" ? "c" : "s"}/${owner}/${slug}`, origin)}`);
  },
  async reject(target, ...reason) {
    await reject(target, reason.join(" "));
    print("Rejected.");
  },
  async block(handle, ...reason) {
    // First, so that nothing arrives behind what is being turned down.
    await call("/api/v1/admin/blocks", { handle, blocked: true });
    const targets = [];
    for await (const { target } of waiting(handle)) targets.push(target);
    for (const target of targets) await reject(target, reason.join(" "));
    print(`Blocked. ${targets.length} rejected.`);
  },
  async unblock(handle) {
    await call("/api/v1/admin/blocks", { handle, blocked: false });
    print("Unblocked.");
  },
  async reports() {
    const { reports } = await getJSON("/api/v1/admin/reports");
    for (const { id, target, reason, createdAt } of reports) print(`${id}  ${createdAt}  ${target}\n  ${safe(reason)}`);
    print(`${reports.length} open`);
  },
  async resolve(id) {
    await call("/api/v1/admin/reports", { id });
    print("Resolved.");
  },
  async revoke(target, ...reason) {
    await call("/api/v1/admin/revocations", { target, reason: reason.join(" ") });
    print("Revoked.");
  },
};

const [name = "list", ...args] = process.argv.slice(2);
const wanted = { show: 1, approve: 1, resolve: 1, unblock: 1, reject: 2, revoke: 2, block: 2 }[name] ?? 0;
if (!Object.hasOwn(commands, name) || args.length < wanted) stop(USAGE);
if (!origin || !token) stop("Set LERP_ORIGIN and LERP_ADMIN_TOKEN.");
await commands[name](...args);
