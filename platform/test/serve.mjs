#!/usr/bin/env node
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { buildSeed } from "../scripts/seed.mjs";
import { SECRET, fixture, listen } from "./harness.mjs";

// The Worker on 127.0.0.1, for as long as one command runs against it. Its
// database is empty but for what the app ships, and it all ends with the
// command. `make community-test` is this with the app's own client.

const [input, command, ...args] = process.argv.slice(2);
if (!command) {
  console.error("usage: serve.mjs <collections.json> <command> [argument...]\n" +
    "The command gets the origin as its last argument, and the admin token as LERP_ADMIN_TOKEN.");
  process.exit(2);
}
const f = fixture({ after() {} });
// One account tries hundreds of sources, to hold the client's rules to the Worker's.
f.env.SUBMISSIONS_A_DAY = "1000";
// Without pictures, so there is nothing to draw a card of.
const seed = buildSeed(JSON.parse(readFileSync(input, "utf8")), { card: () => Buffer.from("card") });
for (const [digest, bytes] of seed.blobs) f.contents.set(digest, bytes);
f.sqlite.exec(seed.sql);

const { origin } = await listen(f);
spawn(command, [...args, origin], { stdio: "inherit", env: { ...process.env, LERP_ADMIN_TOKEN: SECRET } })
  .on("error", (error) => { console.error(error.message); process.exit(1); })
  .on("exit", (status) => process.exit(status ?? 1));
