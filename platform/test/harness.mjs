import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { createServer } from "node:http";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { createWorker } from "../src/index.js";

// The Worker against the real migrations in SQLite, a private R2 in memory, and
// signed Cloudflare Access assertions.

const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const key = { ...publicKey.export({ format: "jwk" }), kid: "test-key", alg: "RS256", use: "sig" };
const ISSUER = "https://lerping-test.cloudflareaccess.com";
const AUDIENCE = "test-audience";
export const SECRET = "revocations_abcdefghijklmnopqrstuvwxyz0123456789";
export const MAIN_EMAIL = "artist@example.com";
export const REMIX_EMAIL = "remixer@example.com";
const worker = createWorker(async (url) => {
  assert.equal(url, `${ISSUER}/cdn-cgi/access/certs`);
  return Response.json({ keys: [key] });
});
const MIGRATIONS = new URL("../migrations/", import.meta.url);
const migrations = readdirSync(MIGRATIONS).sort().map((name) => readFileSync(new URL(name, MIGRATIONS), "utf8"));
export const recordPath = (ref) => "/api/v1/artifacts/" + ref.replace(":sha256:", "/");
export const blobPath = (id) => `/api/v1/blobs/${id}`;
export const digest = (x) => createHash("sha256").update(x).digest("hex");

export function token(email, claims = {}) {
  const enc = (data) => Buffer.from(JSON.stringify(data)).toString("base64url");
  const iat = Math.floor(Date.now() / 1000);
  const message = `${enc({ alg: "RS256", kid: key.kid })}.${enc({ iss: ISSUER, aud: [AUDIENCE], email, iat, exp: iat + 3600, type: "app", ...claims })}`;
  return `${message}.${sign("RSA-SHA256", Buffer.from(message), privateKey).toString("base64url")}`;
}
export function fixture(t) {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec("PRAGMA foreign_keys = ON;");
  for (const migration of migrations) sqlite.exec(migration);
  t.after(() => sqlite.close());
  let primaryReads = 0;
  const DB = {
    withSession(constraint) { assert.equal(constraint, "first-primary"); primaryReads++; return this; },
    prepare(sql) {
      const stmt = sqlite.prepare(sql);
      function bind(...params) {
        // D1 answers a missing row with null, and every call with its rows.
        const all = () => ({ results: stmt.all(...params) });
        return { bind, first: () => stmt.get(...params) ?? null, run: all, all };
      }
      return bind();
    },
    batch(stmts) {
      sqlite.exec("BEGIN");
      try { const results = stmts.map((stmt) => stmt.run()); sqlite.exec("COMMIT"); return results; }
      catch (error) { sqlite.exec("ROLLBACK"); throw error; }
    },
  };
  const contents = new Map();
  const env = {
    DB, ACCESS_ISSUER: ISSUER, ACCESS_AUDIENCE: AUDIENCE, ADMIN_TOKEN: SECRET, SUBMISSIONS_A_DAY: "50",
    MEDIA: {
      put(id, bytes, options) {
        assert.equal(options.onlyIf.etagDoesNotMatch, "*");
        if (!contents.has(id)) contents.set(id, Buffer.from(bytes));
      },
      delete(ids) { for (const id of ids) contents.delete(id); },
      head(id) { return contents.has(id) ? { size: contents.get(id).length } : null; },
      get(id, options) {
        const bytes = contents.get(id);
        if (!bytes) return null;
        const range = options?.range;
        return { size: bytes.length, text: () => bytes.toString("utf8"), arrayBuffer: () => new Uint8Array(bytes).buffer,
          body: range ? bytes.subarray(range.offset, range.offset + range.length) : bytes };
      },
    },
    SITE: { fetch(request) {
      const file = new URL(`../../docs${new URL(request.url).pathname}`, import.meta.url);
      const type = { js: "text/javascript", jpg: "image/jpeg", png: "image/png" }[file.pathname.split(".").at(-1)];
      return type && existsSync(file) ? new Response(readFileSync(file), { headers: { "Content-Type": type } }) : new Response(null, { status: 404 });
    } },
  };
  const fetch = (path, init) => worker.fetch(new Request(`https://lerping.codyh.xyz${path}`, init), env);
  const call = (path, { body, headers, method = body ? "POST" : "GET" } = {}) => fetch(path, {
    method, headers: body && !(body instanceof URLSearchParams) ? { "Content-Type": "application/json", ...headers } : headers,
    body: body && (body instanceof URLSearchParams || typeof body === "string" ? body : JSON.stringify(body)),
  });
  const publish = (body, email = MAIN_EMAIL) => call("/api/v1/publish", { body,
    headers: { "CF-Access-Jwt-Assertion": token(email) } });
  const accept = (id) => sqlite.prepare("UPDATE artifacts SET approval='approved', listing='unlisted', remix_enabled=1 WHERE id=?").run(id);
  const revoke = (target) => call("/api/v1/admin/revocations", {
    body: { target, reason: "Withdrawn by request" }, headers: { Authorization: `Bearer ${SECRET}` },
  });
  t.after(() => assert.ok(primaryReads > 0));
  return { sqlite, fetch, call, publish, accept, revoke, env, contents };
}

/// The same Worker behind a socket, for a client in another process.
export async function listen(f) {
  const server = createServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const response = await f.fetch(req.url, { method: req.method, headers: req.headers, body: chunks.length ? Buffer.concat(chunks) : undefined });
    res.writeHead(response.status, Object.fromEntries(response.headers));
    res.end(Buffer.from(await response.arrayBuffer()));
  });
  await new Promise((ready) => server.listen(0, "127.0.0.1", ready));
  return { server, origin: `http://127.0.0.1:${server.address().port}` };
}
