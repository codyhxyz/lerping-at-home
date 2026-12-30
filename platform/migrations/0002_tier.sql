-- Which built-in collections are recommended and which are extras. Only
-- scripts/seed.mjs writes it; nothing a person publishes has one.
ALTER TABLE listings ADD COLUMN tier TEXT CHECK(tier IS NULL OR (tier IN ('recommended', 'extra') AND built_in = 1));
