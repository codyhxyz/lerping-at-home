# Lerping platform

A Cloudflare Worker at `https://lerping.codyh.xyz`. It serves two things that share a database, a private bucket, a revocation list and a set of limits:

- **Collections** ([docs/collections.md](../docs/collections.md) is the contract): the collections and screensavers people publish, install and vote on, their share pages, and the listings of everything built in.
- **Postcards**: the older links to a single piece, look or playlist by its digest, with their publishing and revocation. Nothing on the site links to them. The app still makes them with **File → Copy Share Link**.

## Local checks

Node 22.13+ runs the suite without dependencies. Tests exercise the Worker against SQLite using the real D1 migration, in-memory private R2, and signed Cloudflare Access test assertions. `make community-test`, from the repository root, puts the same Worker behind a socket (`test/serve.mjs`) and runs the Mac app's own client and `scripts/review.mjs` against it.

```sh
node --test platform/test/

make build/collections.json
cd platform
wrangler d1 migrations apply lerping-platform --local
node scripts/seed.mjs ../build/collections.json --local
wrangler dev --local --var ADMIN_TOKEN:$(openssl rand -hex 32)
```

## Deploy

Needs the `codyh.xyz` zone and R2 in the account, and Workers Paid: checking a submission (up to 9 MiB of base64, hashed) takes far more than the free plan's 10 ms of CPU. Run from the repository root.

```sh
# Once.
cd platform
wrangler d1 create lerping-platform              # put the id it prints in wrangler.toml, for REPLACE-WITH-D1-DATABASE-ID
wrangler r2 bucket create lerping-private-media  # leave it private: no r2.dev, no public host
wrangler d1 migrations apply lerping-platform --remote
wrangler deploy                                  # also creates the lerping.codyh.xyz DNS record
security add-generic-password -a lerping -s lerping-admin -w "$(openssl rand -hex 32)"
security find-generic-password -s lerping-admin -w | tr -d '\n' | wrangler secret put ADMIN_TOKEN
cd ..

# Now, and after any release that adds, renames or removes a shader.
make platform-seed REMOTE=1

# Check.
curl -fsS https://lerping.codyh.xyz/api/v1/listings/collection/lerping/splats
curl -fsS https://lerping.codyh.xyz/sitemap.xml
```

After a change to the Worker or to `docs/`, `cd platform && wrangler deploy` is the whole deploy. A new file in `migrations/` goes first: `wrangler d1 migrations apply lerping-platform --remote`. No Cloudflare Access application is needed for collections; without one, the three postcard routes that use it answer 401.

### The seed

`make platform-seed` prints what the app ships as JSON, renders its posters on this Mac's GPU, and gives both to `scripts/seed.mjs`, which makes the database match its input. It writes `seed.sql` and the pictures to `platform/.seed`, and `--local` or `--remote` applies them: pictures first, then the SQL. A listing gets a new version only when its words, contents or poster changed. A shader the input no longer names stops being shown, and its votes are kept for the day it returns. Votes are never touched.

Posters are portrait 2:3 JPEGs named for the listing's slug. A listing without one has `"poster": null`, and its page shows the first screensaver in it that has a picture. Posters that are not ours to publish are skipped and named in the output: anything drawn with Minecraft's textures, a capture that `Packaging/release-allowlist.json` keeps out of the release, and a screensaver that can show this Mac's own pictures. A capture's listing has its author and license for a summary.

### What the pages say

`src/about.json` holds the words on every built-in screensaver's and collection's page, by slug. Edit it by hand; it ships with the Worker, so a deploy publishes it and no seeding is needed. The opening sentences are also what a search result and a link preview show. `alt` describes the poster for someone who cannot see it, so look at it again when a poster is drawn again. `note` names one of the lines at the top of the file, for what the download leaves out. The tests fail when a built-in one has no words, or two share them. A community listing shows what its author wrote.

### The homepage

`/` is a screen playing what is in the built-in collections, over a strip of their posters. `src/pages.js` draws it and `docs/home.js` runs it: the clips take turns, and a poster under the pointer plays its own. Without the script, or for someone who has asked for less motion, it is a still.

The clips are recordings of the real screensavers. `scripts/clips.mjs` says which, encodes them, writes `src/clips.json` and with `--remote` uploads them to `clips/` in the bucket, which `/clips/<sha256>.mp4` serves to anyone. Minecraft has no clip, for the reason it has no poster.

`docs/index.html` is not the homepage. It sends visitors of the old GitHub Pages address to the site.

### Posters that play

In every grid, a poster plays while the pointer is on it or it has the keyboard's focus. `docs/hover.js` does it, and does nothing for someone who has asked for less motion. The clip starts on the very frame the poster is and goes round without a jump.

`make platform-hover REMOTE=1` records the clips, uploads them to `clips/` and writes `src/hover.json`, from a poster's digest to its clip's. Because the key is the poster's bytes, a poster drawn again stands still until this has run again, and only those are recorded. So after `make platform-seed REMOTE=1` run this, then deploy. `platform-seed` says how many posters are without one. It stops at a clip whose first frame is not its poster. What has no poster has no clip, for the same reasons, and neither has a poster someone in the community made.

### Playing in the browser

A screensaver's page has a Play button when a browser can draw it. Nothing for it is downloaded until the button is pressed. It is not a video: `docs/play/` runs the shader itself with WebGPU, at the window's full resolution and the screen's own rate, and stops when it is closed or its tab is hidden. When the graphics chip cannot keep up it shows every second or third frame, down to 30 a second, and only below that draws fewer pixels.

`make platform-play`, from the repository root, decides which ones those are and makes what they need:

1. `LerpPreview --web-json` prints each shader with everything the app would compile, its looks and its camera.
2. `scripts/msl.mjs` compiles it from Metal to WGSL. The `.metal` file stays the only copy.
3. The app and headless Chrome (`scripts/play-check.mjs`) each draw every look at two moments, one landscape and one portrait. A look more than 0.5 out of 255 from the app's, on average, puts its shader out.
4. What passes goes in `src/play.json`. With `REMOTE=1` the files go to `play/` in the bucket, which `/play/<sha256>.json` and `.lsplat` serve to anyone.

Run it after changing a shader, a preset, a capture or `docs/play/`, then deploy. It stops if something that used to play no longer does.

Everything not in `src/play.json` gets the "Needs the app" icon, and `/screensavers` can leave those out. That is anything with a data provider other than `splat` or `clock`, anything with a `lerp-requires` line, captures the release may not ship, captures over 40 MB, and every shader someone publishes with source of its own. Captures are the ones the app ships, whole.

`Sources/LerpCore/SplatData.swift` and `docs/play/splat.js` draw the same splats in two languages. Change them together; step 3 notices if they part.

### Link previews

X, Slack, LinkedIn and most other unfurlers crop to about 1.91:1, which takes the middle out of a portrait poster. So a shared page's `og:image` is a 1200 by 630 card: the whole poster at one side, the title, author and summary beside it. `scripts/card.mjs` draws it once on the maintainer's Mac with the canvas in `sips`, when a listing is seeded or approved, and it is stored like any other picture. The Worker never draws anything. A listing approved without a card (a bare `curl` to the review route) uses its poster, with the poster's own size declared.

## Review

```sh
export LERP_ORIGIN=https://lerping.codyh.xyz
export LERP_ADMIN_TOKEN=$(security find-generic-password -s lerping-admin -w)
node platform/scripts/review.mjs                        # what is waiting, oldest first
node platform/scripts/review.mjs list <handle>          # from one person
node platform/scripts/review.mjs show <target>          # text, items; source and poster saved to a folder
node platform/scripts/review.mjs approve <target>
node platform/scripts/review.mjs reject <target> <reason>
node platform/scripts/review.mjs block <handle> <reason>  # rejects all they have waiting, and takes no more
node platform/scripts/review.mjs unblock <handle>
node platform/scripts/review.mjs reports
node platform/scripts/review.mjs resolve <report id>
node platform/scripts/review.mjs revoke <listing id or blob:sha256:hex> <reason>
```

A target is a listing id and a version, `collection/ada/neon-nights@2`. An author who sends another update while you read moves the version on, and approving the one you read then fails instead of publishing something unseen.

The Worker has already checked everything in the contract. What is left for a person: whose work it is and under what license; that the poster is of this collection and has nothing of Minecraft's in it; and that the source compiles, runs at a sane speed, and does not flash.

Revoking a listing, or the bytes of any file in it, takes it out of lists, pages and blob serving at once, and resolves the open reports about it. A revoked id cannot be submitted to again. The author sees it as rejected, with the reason "Withdrawn".

Blocking a handle leaves what is approved up; revoke that. A blocked account can still vote.

## Bindings and security

- Use an account-owned D1 database and **private** R2 bucket. Do not enable R2.dev, a public bucket host, public asset aliases, or CDN cache overrides for `/p/*`, `/c/*`, `/s/*`, `/by/*`, `/collections` and `/api/*`.
- Collections accounts are 32 random bytes the app keeps; `accounts` holds only their SHA-256. There is no email and no recovery. New accounts are limited by address (an IPv6 /64 counts as one), opinions and submissions by account. `SUBMISSIONS_A_DAY` in `wrangler.toml` is the most one account can send in a day.
- Keep `run_worker_first = true` so that `docs/index.html` cannot answer for the homepage on this host.
- For postcard publishing only: configure a Cloudflare Access self-hosted application to cover only `/api/v1/publish`, `/api/v1/nominations`, and `/api/v1/receipts/*`. Require email OTP or an IdP that supplies verified email; do not use Bypass, Service Auth, or an IdP that permits unverified email. Enter the team issuer (`https://<team>.cloudflareaccess.com`) and the application AUD in `wrangler.toml`. The Worker also verifies the RS256 assertion against the team's published public keys, including issuer, audience, time window, application type, and email. Sending an email field in a request does not authenticate it. Reports are anonymous and rate limited.
- `ADMIN_TOKEN` is a random base64url token of at least 32 characters. Keep it out of source, browser clients, and logs. Rate-limit namespace IDs must not collide with other bindings in the account.
- Operator D1/R2 access controls the manual postcard review queue. No deployment or account setup is required to run the tests.

## Collections routes

[docs/collections.md](../docs/collections.md) has the table and the shapes. What it leaves open:

- A listing's `updatedAt` is when its current version was approved. `sort=new` orders by first approval, so an update does not make a listing new again. `sort=top` is the 95% Wilson lower bound on likes against dislikes, then favorites, then installs. Pages hold 30, and a cursor carries the last row's sort values, so other listings arriving, leaving or being voted on never shift the next page.
- An `Item` may leave out a null `preset` or `source`, and a `Submission` a null `poster` or `license`. A community shader's short name follows the same pattern as a slug.
- `me/listings` has one entry per listing, for its newest submission. Only the newest submission to a listing waits; an earlier one still waiting is replaced. An account can have 10 listings waiting, and 500 can wait in all.
- A version that is rejected or replaced keeps its words and its number, and loses its files: whatever no other version and no postcard names is deleted from D1, then from R2. So what the bucket holds is what is shown, was shown, or is waiting.
- An approved listing that is withdrawn answers 410. Anything never approved answers 404, as if it did not exist.
- `GET /api/v1/admin/reports` lists open reports and `POST /api/v1/admin/reports` with `{id}` resolves one. `POST /api/v1/admin/blocks` with `{handle, blocked}` shuts one out of publishing or lets it back. `POST /api/v1/admin/reviews` also takes an optional `card`, the base64 link preview.
- `POST /api/v1/reports` and `POST /api/v1/admin/revocations` take listing ids as targets. A share page reports with a plain form.

## Postcard routes

References are `<piece|look|playlist>:sha256:<64 lowercase hex>`. IDs are the lowercase SHA-256 of the UTF-8 RFC 8785 canonical v1 record, with no postcard presentation fields in the digest. JSON parsing rejects duplicate members, invalid Unicode, and non-finite numbers. The Mac URL is always `lerp://open/v1/<kind>/<hex>`; it has no query, fragment, or remote URL override.

| Route | Result |
| --- | --- |
| `GET /p/v1/<kind>/<hex>` | Still, credits and a button that opens it in the app. |
| `GET /api/v1/artifacts/<kind>/<hex>` | Exact canonical native record. `?view=postcard` adds presentation, lineage, and media URLs for the browser. |
| `GET /api/v1/blobs/<hex>` | Revocation-gated private R2 bytes. Supports `HEAD` and one byte range for video. A digest alone is not authorization. |
| `POST /api/v1/publish` | Verified artist submits a portable record. |
| `GET /api/v1/receipts/<hex>` | Verified owner reads quarantine/review status. Other users get 404. |
| `POST /api/v1/nominations` | Verified artist submits `{target, note, artist?}` for editorial consideration. |
| `POST /api/v1/reports` | Anonymous `{target, reason}` for a visible work. |
| `POST /api/v1/admin/revocations` | Admin bearer token + `{target, reason}`; target is an artifact, a listing id or `blob:sha256:<hex>`. |

All JSON writes use `Content-Type: application/json`. Unlisted direct links and their exclusively unlisted bytes carry `X-Robots-Tag: noindex, nofollow`; unlisted is not private. API reads and postcard pages use `Cache-Control: no-store` so previously shared URLs cannot be fulfilled from the Worker/CDN cache after a withdrawal. The revocation query starts at the D1 primary and follows remix and playlist edges. Revoking a work removes bytes owned only by withdrawn works; if the same digest is legitimately shared by an independent live owner, revoke the digest itself to block all uses. Requests already in flight and copies already downloaded (including shaders that ship with the app) cannot be recalled.

### Publishing and review of postcards

Submit a JSON object with these fields:

- `record`: the portable v1 Piece, Look, or Playlist. Pieces have `abi: "lerp-metal-1"`, a `blob:sha256:…` `source`, and an `assets` map. Looks point at an approved `piece:sha256:…`, exact or `null` `preset`, raw `tuning` values, `title` and `authors`; `remixedFrom` may name that Piece or another available Look of the same Piece. Playlists have a `title` and 1–100 unique approved Look refs in order.
- `artist`: `{name, bio?, url?}` to establish the first submission's public profile. URL must be HTTPS. The Access email stays private and subsequent submissions reuse the verified artist.
- `postcard` (optional): `{description?, tags?, still?, video?}`. Tags use `mood`, `motion`, `brightness`, and `medium`. Still/video are SHA-256 hex IDs and allowed only with a new Piece. Use a PNG, JPEG or WebP up to 1 MiB for the still and optionally an MP4 or WebM up to 4 MiB for the clip.
- `uploads` (Piece only): object mapping every source/asset/media SHA-256 to its base64 bytes. Files are independently hashed. The JSON request is capped at 9 MiB, UTF-8 shader source at 512 KiB; do not use this endpoint for large captures. Asset names are the native portable format's fixed allowlist.

A Playlist or parameter-only Look against an approved, explicitly remix-enabled Piece is published immediately, **unlisted**, with `201` and `{state, ref, href}`. A new Piece never publishes directly; `202` returns an opaque receipt and a receipt URL. R2 objects have no serving permission until an approved, visible revision references them. A failed D1 commit, or a deletion cut short, can leave inaccessible orphan bytes; periodically audit bucket keys against `blobs`, which lists only files something names, before deleting old orphans (allow an upload-to-commit grace period).

The review queue is `SELECT * FROM artifacts WHERE approval = 'pending' ORDER BY created_at`; review the `revisions.canonical_json` and the `revision_blobs` referenced by the ID via operator-only tools. Reviewers check authorship, asset rights, the actual still, native syntax/data validation and resource budget before approval. Check video dimensions (≤1 MP) and frame rate (≤30 fps); sniffed formats are not a substitute for decoding or native ingress checks. Do not enable remixes unless rights and the parameter schema allow them. Approve with one guarded D1 update, e.g. `UPDATE artifacts SET approval='approved', listing='unlisted', remix_enabled=1 WHERE id=? AND approval='pending';`. Reject via `approval='rejected'` (leave listing private). A change to the approved record must have a new digest, never rewrite `revisions`. Nominations are reviewed separately; they do not change visibility.

`src/stock.json` holds eight shipped shaders whose digests had links before collections existed, so those links still open. They are resolved in the app and grant no access to R2. To accept remixes of one, register its identical record and source bytes in D1 and R2 and review it like any other piece.
