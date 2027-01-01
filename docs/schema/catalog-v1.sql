-- PHOTO catalog schema v1 (draft for approval)
-- Engine: SQLite 3.43+ (system). Enable: PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;
-- Schema version tracked via PRAGMA user_version (this file sets it to 1).
PRAGMA user_version = 1;

CREATE TABLE volumes (
    id                  TEXT PRIMARY KEY,               -- UUID, app-generated
    volume_uuid         TEXT,                           -- APFS/filesystem UUID where available (may be NULL on exFAT)
    volume_name         TEXT NOT NULL,                  -- last seen name (secondary signal only)
    filesystem_type     TEXT,                           -- apfs | hfs+ | exfat | fat32 …
    total_bytes         INTEGER,
    free_bytes_seen     INTEGER,
    first_seen_at       TEXT NOT NULL,                  -- ISO-8601 UTC
    last_seen_at        TEXT,
    is_online           INTEGER NOT NULL DEFAULT 0,     -- cached hint; availability is always re-derived live
    user_label          TEXT                            -- e.g. "SSD – Weddings 2026"
);
CREATE UNIQUE INDEX volumes_uuid_uq ON volumes(volume_uuid) WHERE volume_uuid IS NOT NULL;

CREATE TABLE folders (
    id                  TEXT PRIMARY KEY,
    volume_id           TEXT NOT NULL REFERENCES volumes(id) ON DELETE CASCADE,
    relative_path       TEXT NOT NULL,                  -- POSIX relative to volume root, '' for root
    last_seen_at        TEXT,
    UNIQUE(volume_id, relative_path)
);

CREATE TABLE camera_bodies (                            -- user-configured (Settings → Camera Support)
    id                  TEXT PRIMARY KEY,
    make                TEXT NOT NULL,                  -- normalised, e.g. FUJIFILM
    model               TEXT NOT NULL,                  -- e.g. X-H2S
    nickname            TEXT,                           -- e.g. "Body 1 – Weddings"
    role                TEXT,                           -- free text / enum later
    notes               TEXT,
    UNIQUE(make, model, nickname)
);

CREATE TABLE assets (
    id                  TEXT PRIMARY KEY,               -- UUID, stable across relinks
    volume_id           TEXT NOT NULL REFERENCES volumes(id),
    folder_id           TEXT NOT NULL REFERENCES folders(id),
    relative_path       TEXT NOT NULL,                  -- from volume root, POSIX separators
    filename            TEXT NOT NULL,
    extension           TEXT NOT NULL,                  -- normalised lower-case, no dot
    kind                TEXT NOT NULL CHECK(kind IN ('jpeg','raw','tiff','heic','dng','other')),
    file_size           INTEGER NOT NULL,
    mtime_ns            INTEGER NOT NULL,               -- nanoseconds since epoch as reported at scan
    capture_time        TEXT,                           -- ISO-8601 from EXIF DateTimeOriginal if present
    camera_body_id      TEXT REFERENCES camera_bodies(id),
    camera_make         TEXT,                           -- as-read (unmatched bodies still indexed)
    camera_model        TEXT,
    rating              INTEGER CHECK(rating IS NULL OR rating BETWEEN 0 AND 5),
    colour_label_id     INTEGER CHECK(colour_label_id IS NULL OR colour_label_id BETWEEN 1 AND 6),
    external_label_raw  TEXT,                           -- unknown xmp:Label preserved verbatim, never auto-overwritten
    flag                TEXT CHECK(flag IS NULL OR flag IN ('pick','reject')),
    fingerprint_fast    TEXT,                           -- tier-1: hash(size|mtime_ns|head/tail blocks) — see doc 06
    fingerprint_sha256  TEXT,                           -- tier-3: full-file SHA-256, computed selectively/on ingest
    ingest_job_id       TEXT,
    first_indexed_at    TEXT NOT NULL,
    last_seen_at        TEXT,
    UNIQUE(volume_id, relative_path)
);
CREATE INDEX assets_capture_idx      ON assets(capture_time);
CREATE INDEX assets_body_idx         ON assets(camera_body_id);
CREATE INDEX assets_rating_label_idx ON assets(rating, colour_label_id, flag);
CREATE INDEX assets_sha_idx          ON assets(fingerprint_sha256) WHERE fingerprint_sha256 IS NOT NULL;

CREATE TABLE metadata_cache (                           -- display/index fields ONLY; file+sidecar remain authoritative
    asset_id            TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
    caption             TEXT,
    headline            TEXT,
    creator             TEXT,
    copyright           TEXT,
    description         TEXT,
    gps_lat             REAL,
    gps_lon             REAL,
    source_xmp_hash     TEXT,                           -- hash of metadata as last read (change detection)
    extended_json       TEXT,                           -- schema v2 (PHOTO 1.3): full PhotoMetadata JSON incl. IPTC fields
    read_at             TEXT NOT NULL
);

CREATE TABLE asset_keywords (
    asset_id            TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    keyword             TEXT NOT NULL,                  -- flat keyword (dc:subject member)
    hierarchical        TEXT,                           -- lr:hierarchicalSubject member, e.g. "A|B|C"
    PRIMARY KEY(asset_id, keyword, hierarchical)
);
CREATE INDEX keywords_kw_idx ON asset_keywords(keyword);

CREATE TABLE adjustments (                              -- Refine is non-destructive; originals untouched
    asset_id            TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
    version             INTEGER NOT NULL DEFAULT 1,
    engine              TEXT NOT NULL,                  -- 'apple-ciraw' | 'libraw'
    settings_json       TEXT NOT NULL,                  -- WB/exposure/etc. per engine schema version inside JSON
    updated_at          TEXT NOT NULL
);

CREATE TABLE sidecars (
    asset_id            TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
    relative_path       TEXT NOT NULL,                  -- alongside original, e.g. "2026/…/DSC0312.xmp"
    sha256              TEXT,
    last_written_at     TEXT,
    last_verified_at    TEXT,
    backup_ref          TEXT                            -- catalog-side backup location of pre-write copy
);

CREATE TABLE cache_files (                              -- thumbnails/previews are disposable, rebuildable
    asset_id            TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    cache_kind          TEXT NOT NULL CHECK(cache_kind IN ('thumb256','thumb512','preview1600','preview2560')),
    relative_path       TEXT NOT NULL,                  -- under Application Support/Caches cache root
    byte_size           INTEGER,
    width               INTEGER,
    height              INTEGER,
    source_fingerprint  TEXT,                           -- assets.fingerprint_fast at generation time
    generated_at        TEXT NOT NULL,
    PRIMARY KEY(asset_id, cache_kind)
);

CREATE TABLE ingest_jobs (
    id                  TEXT PRIMARY KEY,
    kind                TEXT NOT NULL,                  -- 'scan' | 'copy-ingest' | 'relink-scan'
    source_volume_id    TEXT REFERENCES volumes(id),
    started_at          TEXT NOT NULL,
    finished_at         TEXT,
    files_seen          INTEGER DEFAULT 0,
    files_copied        INTEGER DEFAULT 0,
    files_verified      INTEGER DEFAULT 0,
    errors_json         TEXT
);

CREATE TABLE relink_candidates (
    id                  TEXT PRIMARY KEY,
    asset_id            TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    candidate_volume_id TEXT REFERENCES volumes(id),
    candidate_path      TEXT NOT NULL,
    score               INTEGER NOT NULL,               -- 0..100, breakdown in score_json
    score_json          TEXT NOT NULL,
    status              TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','confirmed','rejected')),
    created_at          TEXT NOT NULL
);
CREATE INDEX relink_pending_idx ON relink_candidates(status, asset_id);

CREATE TABLE resource_packs (                           -- Camera Support downloads/imports (doc 09)
    id                  TEXT PRIMARY KEY,
    kind                TEXT NOT NULL,                  -- 'camera-profile' | 'lens-profile' | …
    subject             TEXT NOT NULL,                  -- make/model or lens id
    source_url          TEXT,
    licence_ref         TEXT NOT NULL,
    byte_size           INTEGER,
    sha256              TEXT,
    install_path        TEXT,
    status              TEXT NOT NULL CHECK(status IN ('available','installed','invalid','removed')),
    installed_at        TEXT
);

CREATE TABLE export_presets (
    id                  TEXT PRIMARY KEY,
    name                TEXT NOT NULL,
    format              TEXT NOT NULL DEFAULT 'jpeg',
    max_bytes           INTEGER,                        -- NULL = no size cap
    quality_floor       REAL NOT NULL DEFAULT 0.70,     -- never encode below this for a size cap
    max_dimension       INTEGER,
    strip_unshared      INTEGER NOT NULL DEFAULT 0
);

-- Full-text search over filename/caption/keywords (populated from metadata_cache + asset_keywords)
CREATE VIRTUAL TABLE assets_fts USING fts5(filename, caption, headline, creator, content='',
    tokenize='unicode61 remove_diacritics 2');
