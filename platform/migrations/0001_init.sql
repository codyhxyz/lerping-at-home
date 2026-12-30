CREATE TABLE artists (
  id TEXT PRIMARY KEY,
  verified_email TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  bio TEXT,
  url TEXT,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
) STRICT;

CREATE TABLE artifacts (
  id TEXT PRIMARY KEY CHECK(length(id) = 64 AND id NOT GLOB '*[^0-9a-f]*'),
  kind TEXT NOT NULL CHECK(kind IN ('piece', 'look', 'playlist')),
  artist_id TEXT NOT NULL REFERENCES artists(id),
  approval TEXT NOT NULL CHECK(approval IN ('pending', 'approved', 'rejected')),
  listing TEXT NOT NULL CHECK(listing IN ('private', 'unlisted', 'listed')),
  remix_enabled INTEGER NOT NULL DEFAULT 0 CHECK(remix_enabled IN (0, 1)),
  title TEXT NOT NULL,
  description TEXT,
  tags TEXT NOT NULL DEFAULT '{}' CHECK(json_valid(tags) AND json_type(tags) = 'object'),
  receipt TEXT UNIQUE,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CHECK(approval = 'approved' OR listing = 'private'),
  CHECK(remix_enabled = 0 OR (kind = 'piece' AND approval = 'approved'))
) STRICT;
CREATE INDEX review_queue ON artifacts(created_at) WHERE approval = 'pending';

-- The artifact ID is its exact revision digest. Changes create a new artifact,
-- not a silent update to the record behind a shared postcard.
CREATE TABLE revisions (
  id TEXT PRIMARY KEY REFERENCES artifacts(id),
  canonical_json TEXT NOT NULL CHECK(json_valid(canonical_json))
) STRICT;
CREATE TRIGGER immutable_revision_update BEFORE UPDATE ON revisions BEGIN
  SELECT RAISE(ABORT, 'revisions are immutable');
END;
CREATE TRIGGER immutable_revision_delete BEFORE DELETE ON revisions BEGIN
  SELECT RAISE(ABORT, 'revisions are immutable');
END;

CREATE TABLE lineage (
  artifact_id TEXT NOT NULL REFERENCES revisions(id),
  target_id TEXT NOT NULL REFERENCES revisions(id),
  relation TEXT NOT NULL CHECK(relation IN ('remix_of', 'contains')),
  position INTEGER NOT NULL DEFAULT 0 CHECK(position >= 0),
  PRIMARY KEY(artifact_id, relation, position),
  UNIQUE(artifact_id, relation, target_id),
  CHECK(artifact_id <> target_id)
) STRICT;
CREATE INDEX lineage_target ON lineage(target_id);

CREATE TABLE blobs (
  sha256 TEXT PRIMARY KEY CHECK(length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
  size INTEGER NOT NULL CHECK(size > 0)
) STRICT;
CREATE TABLE revision_blobs (
  artifact_id TEXT NOT NULL REFERENCES revisions(id),
  sha256 TEXT NOT NULL REFERENCES blobs(sha256),
  role TEXT NOT NULL,
  content_type TEXT NOT NULL,
  PRIMARY KEY(artifact_id, role)
) STRICT;
CREATE INDEX blob_references ON revision_blobs(sha256, artifact_id);

CREATE TABLE nominations (
  artist_id TEXT NOT NULL REFERENCES artists(id),
  target TEXT NOT NULL,
  note TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'new' CHECK(state IN ('new', 'accepted', 'declined')),
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY(artist_id, target)
) STRICT;

CREATE TABLE reports (
  id TEXT PRIMARY KEY,
  target TEXT NOT NULL,
  reason TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'new' CHECK(state IN ('new', 'resolved')),
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
) STRICT;

CREATE TABLE revocations (
  target TEXT PRIMARY KEY,
  reason TEXT NOT NULL,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
) STRICT;

-- Dirty roots include directly revoked artifacts and every owner of explicitly
-- revoked bytes. Follow incoming lineage edges so dependent works stop too.
CREATE VIEW withdrawn_artifacts AS
  WITH RECURSIVE withdrawn(id) AS (
    SELECT a.id FROM artifacts a JOIN revocations k ON k.target = a.kind || ':sha256:' || a.id
    UNION
    SELECT b.artifact_id FROM revision_blobs b JOIN revocations k ON k.target = 'blob:sha256:' || b.sha256
    UNION
    SELECT l.artifact_id FROM lineage l JOIN withdrawn w ON l.target_id = w.id
  ) SELECT id FROM withdrawn;

CREATE VIEW public_artifacts AS
  WITH RECURSIVE hidden(id) AS (
    SELECT id FROM artifacts WHERE approval <> 'approved' OR listing = 'private'
    UNION
    SELECT id FROM withdrawn_artifacts
    UNION
    SELECT l.artifact_id FROM lineage l JOIN hidden h ON l.target_id = h.id
  ) SELECT a.* FROM artifacts a WHERE a.id NOT IN (SELECT id FROM hidden);

-- Collections (docs/collections.md). An account is a random token; only its
-- digest is kept, so a copy of this table signs nobody in.
CREATE TABLE accounts (
  id TEXT PRIMARY KEY,
  token_sha256 TEXT NOT NULL UNIQUE CHECK(length(token_sha256) = 64),
  handle TEXT UNIQUE,
  blocked INTEGER NOT NULL DEFAULT 0 CHECK(blocked IN (0, 1)), -- may vote, may not publish
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
) STRICT;

-- `version` points at the approved listing_versions row on show; 0 is none.
-- The counters belong to the triggers below and nothing else writes them.
CREATE TABLE listings (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL CHECK(kind IN ('collection', 'screensaver')),
  owner TEXT NOT NULL,
  slug TEXT NOT NULL,
  account_id TEXT REFERENCES accounts(id),
  built_in INTEGER NOT NULL DEFAULT 0 CHECK(built_in IN (0, 1)),
  position INTEGER,
  version INTEGER NOT NULL DEFAULT 0 CHECK(version >= 0),
  approved_at TEXT, -- the first approval, so an update does not make a listing new again
  updated_at TEXT,
  likes INTEGER NOT NULL DEFAULT 0 CHECK(likes >= 0),
  dislikes INTEGER NOT NULL DEFAULT 0 CHECK(dislikes >= 0),
  favorites INTEGER NOT NULL DEFAULT 0 CHECK(favorites >= 0),
  installs INTEGER NOT NULL DEFAULT 0 CHECK(installs >= 0),
  -- Wilson lower bound at 95%, rounded so that "no evidence" is one value and
  -- the tie-breakers get their turn.
  score REAL GENERATED ALWAYS AS (CASE WHEN likes = 0 THEN 0.0 ELSE round(
    ((likes + 1.9208) / (likes + dislikes)
      - 1.96 * sqrt(1.0 * likes * dislikes / (likes + dislikes) + 0.9604) / (likes + dislikes))
    / (1 + 3.8416 / (likes + dislikes)), 9) END) STORED,
  CHECK(id = kind || '/' || owner || '/' || slug),
  CHECK((built_in = 1) = (owner = 'lerping')),
  CHECK((built_in = 1) = (account_id IS NULL)),
  CHECK(version = 0 OR (approved_at IS NOT NULL AND updated_at IS NOT NULL))
) STRICT;
CREATE INDEX listings_top ON listings(score, favorites, installs, id);
CREATE INDEX listings_new ON listings(approved_at, id);
CREATE INDEX listings_account ON listings(account_id);
-- A download's folder and its shaders' names are owner and slug, without the kind.
CREATE UNIQUE INDEX one_name_per_owner ON listings(owner, slug) WHERE built_in = 0;

CREATE TABLE listing_versions (
  listing_id TEXT NOT NULL REFERENCES listings(id),
  version INTEGER NOT NULL CHECK(version > 0),
  -- 'replaced' is a submission its author superseded before it was reviewed.
  state TEXT NOT NULL CHECK(state IN ('pending', 'approved', 'rejected', 'replaced')),
  title TEXT NOT NULL,
  summary TEXT NOT NULL,
  license TEXT,
  items TEXT NOT NULL CHECK(json_valid(items) AND json_type(items) = 'array'),
  poster TEXT REFERENCES blobs(sha256),
  poster_width INTEGER,
  poster_height INTEGER,
  card TEXT REFERENCES blobs(sha256), -- the 1200x630 link preview, made at review
  reason TEXT,
  created_at TEXT NOT NULL,
  reviewed_at TEXT,
  PRIMARY KEY(listing_id, version),
  CHECK((poster IS NULL) = (poster_width IS NULL) AND (poster IS NULL) = (poster_height IS NULL))
) STRICT;
CREATE UNIQUE INDEX one_pending_version ON listing_versions(listing_id) WHERE state = 'pending';
-- What deleting a blob has to look through.
CREATE INDEX listing_version_posters ON listing_versions(poster);
CREATE INDEX listing_version_cards ON listing_versions(card);

-- A version turned down or replaced has none: nobody will be shown it again.
CREATE TABLE listing_blobs (
  listing_id TEXT NOT NULL,
  version INTEGER NOT NULL,
  sha256 TEXT NOT NULL REFERENCES blobs(sha256),
  content_type TEXT NOT NULL,
  PRIMARY KEY(listing_id, version, sha256),
  FOREIGN KEY(listing_id, version) REFERENCES listing_versions(listing_id, version)
) STRICT;
CREATE INDEX listing_blob_references ON listing_blobs(sha256);

-- What the app ships, written by scripts/seed.mjs. A submission may name only
-- these without a source.
CREATE TABLE catalogue (
  shader TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  listing_id TEXT NOT NULL UNIQUE REFERENCES listings(id),
  collection_id TEXT REFERENCES listings(id),
  presets TEXT NOT NULL CHECK(json_valid(presets) AND json_type(presets) = 'array')
) STRICT;

CREATE TABLE opinions (
  account_id TEXT NOT NULL REFERENCES accounts(id),
  listing_id TEXT NOT NULL REFERENCES listings(id),
  vote INTEGER NOT NULL CHECK(vote IN (-1, 0, 1)),
  favorite INTEGER NOT NULL CHECK(favorite IN (0, 1)),
  PRIMARY KEY(account_id, listing_id)
) STRICT;
CREATE TABLE installs (
  account_id TEXT NOT NULL REFERENCES accounts(id),
  listing_id TEXT NOT NULL REFERENCES listings(id),
  PRIMARY KEY(account_id, listing_id)
) STRICT;

-- Counting in the same statement that stores the opinion is what keeps the two
-- in step however often, and however concurrently, a client repeats itself.
CREATE TRIGGER opinion_added AFTER INSERT ON opinions BEGIN
  UPDATE listings SET likes = likes + (NEW.vote = 1), dislikes = dislikes + (NEW.vote = -1),
    favorites = favorites + NEW.favorite WHERE id = NEW.listing_id;
END;
CREATE TRIGGER opinion_changed AFTER UPDATE ON opinions BEGIN
  UPDATE listings SET likes = likes + (NEW.vote = 1) - (OLD.vote = 1),
    dislikes = dislikes + (NEW.vote = -1) - (OLD.vote = -1),
    favorites = favorites + NEW.favorite - OLD.favorite WHERE id = NEW.listing_id;
END;
CREATE TRIGGER install_added AFTER INSERT ON installs BEGIN
  UPDATE listings SET installs = installs + 1 WHERE id = NEW.listing_id;
END;

CREATE VIEW withdrawn_versions AS
  SELECT v.listing_id, v.version FROM listing_versions v JOIN revocations k ON k.target = v.listing_id
  UNION
  SELECT b.listing_id, b.version FROM listing_blobs b JOIN revocations k ON k.target = 'blob:sha256:' || b.sha256;

-- The only door to listing content for anyone but the reviewer.
CREATE VIEW public_listings AS
  SELECT l.*, v.title, v.summary, v.license, v.items, v.poster, v.poster_width, v.poster_height, v.card
  FROM listings l JOIN listing_versions v ON v.listing_id = l.id AND v.version = l.version
  WHERE v.state = 'approved' AND NOT EXISTS (
    SELECT 1 FROM withdrawn_versions w WHERE w.listing_id = v.listing_id AND w.version = v.version);
