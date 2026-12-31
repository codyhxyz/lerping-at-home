# Collections

A collection is a named, ordered set of screensavers with a poster. It is what
people install, share and vote on. A single screensaver can be published,
installed and voted on too, but collections are the front door.

This file is the contract between the app, the saver and the platform Worker.
Change it first, then the code.

## Vocabulary

| Word | Meaning |
| --- | --- |
| Screensaver | One shader, with all its presets. What the code calls a shader. |
| Look | One (shader, preset) pair. The rotation's unit. |
| Collection | Screensavers and looks chosen by one author, with title, summary and poster. |
| Listing | The public, votable page of a collection or a screensaver. Stable id, mutable contents. |
| Installed | In this Mac's workspace: in the Library, the arrows, Shortcuts and the rotation. |

## Ids

`owner/slug`. Both match `^[a-z0-9][a-z0-9-]{0,38}[a-z0-9]$`. No dots, no
slashes, no uppercase. `lerping` is the reserved owner of everything built in.
A listing id adds the kind: `collection/lerping/scenes`,
`screensaver/lerping/water`, `collection/ada/neon-nights`. No collection and
screensaver of one author share a slug: `owner/slug` alone names a download's
folder, its shaders and its key in the record.

## Built-in collections

One per shelf in `LerpShaderCategory.shelves`. A built-in shader belongs to the
collection its own `// lerp-category:` line names, so a new shader joins without
a table elsewhere. That goes by the file the app ships. A copy the user saved
over it is what opens and plays, and membership, votes and posters stay with the
original. The table holds only what the files cannot say:

| Collection | Tier | Summary | Cover |
| --- | --- | --- | --- |
| Scenes | recommended | Places to rest your eyes on. | `lantern-hill`, then `dusk-terrain` |
| Splats | recommended | Real places and objects, captured in 3D. | `splat-castle` |
| Simulations | recommended | Systems that grow, flow and settle. | `ink-fluid` |
| Abstract | recommended | Light, glass and moving form. | `prism-caustics` |
| SimReady | extra | NVIDIA's robot-training objects, dropped, sorted and taken apart. | `simready-spill` |
| Fractals | extra | Endless detail, slowly explored. | `mandelbulb` |
| Gradients | extra | Slow washes of color. | `mesh-gradient` |
| Patterns | extra | Dots, waves and print textures. | `halftone-cmyk` |
| Minecraft | extra | Worlds drawn with your own copy of the game. | `overworld` |

A collection with no shader that can run on this Mac is not shown (Minecraft
without the game, Splats and SimReady in a build without
their assets). The first cover that can
run is the one shown.

## Posters

Portrait, 2:3. A collection or a screensaver may supply an image; without one,
the poster is the existing still of its cover look, rendered at 640×960 instead
of 240×360. Same `RotationThumbnails` path and cache, larger recipe. The
built-in covers, the second of Scenes' included, are baked by `--thumbnails`
next to the gallery stills. No
poster binary goes in git, and nothing drawn with Minecraft's textures is ever
uploaded: on the platform Scenes shows its second cover, and Minecraft none. Nor
is a still of a capture the release may not ship, or of a screensaver that can
show this Mac's own pictures. A capture's listing has its credit for a summary.

## What "installed" means

One representation, one writer, one store, exactly as for the rotation. The
ByHost `rotationState` record gains one optional field, written by the same
single assignment:

```
"collections": { "lerping/scenes": [], "ada/neon-nights": ["water", "ada.neon-nights.sign"] }
```

- The value lists the shaders a downloaded collection brings, by name. It is
  empty for a built-in collection, whose shaders say so themselves.
- **Absent means never chosen**: everything on disk is installed. That is every
  user from before this feature, everyone who closed the Welcome window
  without installing anything, and a saver installed without the playground.
- Once present, a shader is installed when any of these holds: it is in the
  user's personal `Shaders` folder; it is built in and its category's collection
  is a key; it is built in and has no known category; some key's list names it.
- `ShaderLibrary.installed` holds this value and `discover()` applies it, so a
  shader that is not installed is simply absent, the way an unsupported one is.
  Every existing caller is then right without being edited. `discoverAll()` is
  the unfiltered list, for the Collections UI only.
- The saver sets it from the record it already reads, before it discovers.

A built-in shader that a download names while its own collection is not installed
is **borrowed**. Each playlist it is in gains one optional field, which the saver
has no use for:

```
"kept": { "water": { "disabled": ["water/Calm"], "roster": ["", "Deep"] } }
```

That is the user's own picks in it, put away. `disabled` and `roster` of the
playlist go on being all there is to know about what plays.

Rules for changing it (`RotationStore`, one locked read-modify-write each):

1. **Installing adds to the rotation.** Earlier picks inside that collection
   come back as they were; if that leaves nothing of it playing, all of it does.
   In a `closed` playlist its looks are added explicitly.
2. **A downloaded collection plays only the looks it lists.** Other looks of a
   built-in shader it borrows are switched off for as long as it does. When the
   shader's own collection is installed, or the last download that names it
   leaves, the picks put away come back, with what the user changed meanwhile.
   Looks of a shader that was already installed are not touched, except that the
   listed ones turn on. Updating one leaves the user's picks in it alone, all of
   it switched off among them: only what the author put on the list or took off
   it changes.
3. **Removing never forgets.** The off keys and roster of a shader that is no
   longer installed stay in the record through any number of later writes, and
   apply again when it returns.
4. **Removing may not empty the rotation.** It throws; nothing changes.
5. **First choice.** Until the Welcome window is answered there is no
   record, nothing is installed, and installing X leaves only X. Closing the
   window without installing anything is an answer: the record is stored as it
   stands, without `collections`. So is a launch with no record on a Mac where
   the window was shown, or the app used, before. With a record but no
   `collections`, everything on disk is already installed, so the first change
   starts from all of it.
6. A new built-in collection in an app update is not installed for someone who
   has chosen. A new shader in an installed collection is.

`scripts/verify-rotation.py` treats a look from a collection that is not
installed as a violation, like any other switched-off look.

## Packs

Splats and SimReady are nine tenths of what the app would weigh, so the app
people download leaves out what they are drawn from. `packs.json`, among the
saver's resources, names it: for each collection's slug the files, their digests
and their sizes. `scripts/release-pack.py` writes it and uploads the files; the
Worker serves them at `/release/<sha256>.<ext>`. A build without `packs.json`,
which is what `make saver` and `make playground` make, carries everything.

- Installing such a collection downloads its pack first. The collection counts
  as installed, and its shaders are discovered, once the pack is here.
- A pack is gathered in `~/Library/Application Support/Lerping/Packs/.incoming/<slug>`,
  each file under its digest, and moved to `Packs/<slug>` whole. The screensaver
  reads it there. A file whose bytes are not the ones named is thrown away.
- `.incoming/<slug>` is the note that a download is wanted. A launch that finds
  one carries on, and keeps every file that had finished. **Stop** deletes it.
- Installing a community collection that borrows a look from a pack downloads
  the pack too. Removing a collection deletes its pack, unless something else in
  the workspace is drawn from it.
- An update whose pack differs fetches the files that changed. The old pack
  plays until then.
- The first version with packs takes them out of the screensaver it replaces.
- `Showcase/<shader>.mp4` in the app shows each of them before it is downloaded
  (`make showcase`).

## Downloads

A community screensaver installs as a collection of one, by the same steps.

`~/Library/Application Support/Lerping/Collections/<owner>.<slug>/`

```
collection.json                 the listing, less what this app does not have
poster                          image bytes, when it has one
Shaders/<owner>.<slug>.<name>.metal
```

- Scanned at the lowest priority, so a download can never shadow a built-in or
  a personal shader. The Library shows them on a shelf named for the collection.
- Written to a temporary directory and moved into place only when every file has
  matched its SHA-256 and every shader has compiled. Any failure installs
  nothing and says why.
- Shader source only: at most 512 KiB, UTF-8, no NUL, no `#include`, `#import`,
  `__has_include` or `_Pragma`, and no look that needs an image or a capture.
  Client and Worker both check, by the same rule: `make community-test` puts one
  table of sources, names and licenses to both.
- Nothing is fetched until the user opens Community, presses Install, or votes.

## Opinions

Like, dislike and favorite, for collections and screensavers, built in or not.
Like and dislike exclude each other; favorite is separate.

The user's own opinions live in
`~/Library/Application Support/Lerping/opinions.json` and work offline. Each
carries whether the server has it; unsent ones go out after a change and when
Discover opens. Counts always come from the server and are blank without it.
Dislikes affect ranking and are never shown as a number.

## Accounts

The first vote, community install or publish asks the Worker for an account: a
random token, kept in `~/Library/Application Support/Lerping/account.json` with
mode 0600. (Not the Keychain: local builds are ad-hoc signed, and every deploy
would prompt.) No email. Publishing also claims a handle, which becomes the
owner in ids.

## Review

Nothing a stranger uploads is served to anyone but its author until it is
approved: no text, no image, no source. Approval makes it listed. An update to a
listing is reviewed too, and the approved version stays up meanwhile.
`platform/scripts/review.mjs` is the queue. Reports and revocations work as they
do for postcards. The files of a version that is rejected, or replaced before it
was reviewed, are deleted unless something else names them. The app keeps its own
copy of what it sent, in `~/Library/Application Support/Lerping/Submissions`, so
a rejected listing can be corrected. A blocked handle can vote and not publish.

## HTTP

Origin `https://lerping.codyh.xyz`. JSON, `no-store`. `Authorization: Bearer
<token>` where marked. Errors are `{"error": "<sentence>"}`.

| Route | Auth | Result |
| --- | --- | --- |
| `POST /api/v1/accounts` | | `201 {"token"}`. Rate limited by address. |
| `GET /api/v1/me` | yes | `{"handle": string or null}` |
| `PUT /api/v1/me` | yes | `{"handle"}`. `409` when taken. A claimed handle does not change. |
| `GET /api/v1/listings?kind=&sort=top\|new&q=&cursor=` | | `{"listings": [Listing], "next": cursor or null}`. Approved community listings only. |
| `GET /api/v1/listings/<kind>/<owner>/<slug>` | | `Listing` |
| `POST /api/v1/listings/counts` | | `{"ids": [≤200]}` to `{"counts": {id: Counts}}`. How built-ins get theirs. |
| `PUT /api/v1/opinions/<kind>/<owner>/<slug>` | yes | `{"vote": -1\|0\|1, "favorite": bool}` to `Counts`. Idempotent. |
| `POST /api/v1/installs/<kind>/<owner>/<slug>` | yes | `Counts`. Counted once per account. |
| `POST /api/v1/listings` | yes | `Submission` to `202 {"id", "state": "pending"}` |
| `GET /api/v1/me/listings` | yes | `{"listings": [{"id","title","state","reason","live"}]}`, state `pending`, `approved` or `rejected`: the newest version's. `live` is whether any version is on show. |
| `GET /api/v1/admin/queue?owner=&cursor=` | admin | `{"queue": [{"target","id","live","title","items": int,"sources": int,"submittedAt"}], "next": cursor or null, "waiting": int}`. Oldest first, 50 at a time. |
| `GET /api/v1/admin/queue?target=` | admin | One submission, with its items, sources and poster digests |
| `POST /api/v1/admin/reviews` | admin | `{"target", "decision": "approve"\|"reject", "reason"?}` |
| `POST /api/v1/admin/blocks` | admin | `{"handle", "blocked": bool}` |
| `GET /api/v1/admin/blobs/<hex>` | admin | Pending bytes, for the reviewer |
| `GET /api/v1/admin/reports` | admin | Open reports. `POST {"id"}` resolves one. |
| `GET /c/<owner>/<slug>`, `/s/<owner>/<slug>` | | Page with `og:` tags and the poster. The link people share. |
| `GET /by/<owner>` | | Page of everything one author has on show. Their name on a listing's page links to it. |
| `GET /` | | Homepage: the built-in collections, recommended and extras, over clips of them, then the best liked community ones. |
| `GET /collections` | | Page of approved and built-in collections. |

```
Counts     {"likes": 12, "favorites": 4, "installs": 90}
Item       {"title": "Water · Deep", "shader": "water", "preset": "Deep", "source": null}
Listing    {"id","kind","owner","slug","title","summary","poster": path or null,
            "builtIn": bool,"version": int,"updatedAt": iso8601,"counts": Counts,"items": [Item]}
Submission {"kind","slug","title","summary","license": SPDX or null,"items": [Item],
            "poster": hex or null,"uploads": {hex: base64}}
```

- `source` is null for a built-in shader and otherwise the SHA-256 of the
  `.metal` bytes, served by `GET /api/v1/blobs/<hex>`.
- `preset` is a preset name, null for the shader's declared defaults, or `"*"`
  for every look, the same meanings `LerpRotationEntry` gives them.
- For a community shader, `shader` is its short name; the app adds the
  `<owner>.<slug>.` prefix.
- 1 to 100 items. Title ≤ 80 bytes, summary and item title ≤ 160, preset name
  ≤ 120, poster JPEG ≤ 1 MiB. A submission is at most 9 MiB of JSON. An account
  has at most 10 waiting and sends at most 50 a day, sending one again included,
  and at most 500 wait in all.
- Text has something in it to see, and no control, line break or mark that
  reorders what is around it. A preset name also has no quote, no other invisible
  character, and is not a path, `*` or `Defaults`.
- `license` is SPDX. It may be null when no item has a `source`: a list of what
  the app ships has nothing in it to license.
- A listing that never was, or is not approved, answers `404`; a withdrawn one
  `410`.
- A slug the author already uses for the other kind is refused with `409`.
- `lerp://collection/<owner>/<slug>` and `lerp://screensaver/<owner>/<slug>`
  open Discover on that listing. They never install anything by themselves.

## The interface

Discover is one window with three tabs: **Collections**, **Community**,
**Picks**. Picks is the editorial view that was there before. A pick whose
collection is not installed has that collection's Install button in place of
Open in Tune and Add to Rotation.

- Collections and Community show a strip of portrait cards that scrolls
  sideways and never vertically. The poster takes nearly the full height. Under
  it, in a space of its own, are the title, the summary and the button. Nothing
  is drawn over the poster.
- Recommended and Extras are separate, labelled runs of the strip.
- The button says **Install** or **Remove**, and shows progress in between. For a
  collection with a pack that is not here it says **Download** and how much, and
  the progress has a stop button.
- Clicking a poster opens the collection: its screensavers as tiles that play on
  hover, each with its own like, dislike and favorite, and **Copy Link**. A tile
  opens its screensaver in the editor, or that screensaver's page when it is not
  installed. Tiles take the arrow keys, Return and Space.
- Community's bar has **Publish…** and **My Submissions…**. Each of those that is
  live has **Copy Link**, whatever became of its newest version.
- An import of a look whose collection is not installed says which collection it
  is in, and opens it.
- First launch, with no rotation stored, shows **Welcome to Lerping@Home**, which
  Help opens again. Its sidebar lists **Originals**, the built-in collections, and
  then **Community**, by Top or New. The rest is one collection: its name, its
  summary, its button, and one screensaver at a time, playing, with arrows and a
  strip of the others.
- **Continue** goes to the next collection, Originals first, so going through them
  all is pressing one button. One button at a time is the blue one: the
  collection's, or Continue once that is dealt with. Return presses it. Left and
  right go through the screensavers, up and down through the collections.
- **Done** is there from the first community collection on. With nothing chosen
  the last button is **Install Recommended**, which never downloads a pack.
  Closing the window without installing anything keeps everything that is here.
- Labels state the fact and stop. No explanatory clauses.
