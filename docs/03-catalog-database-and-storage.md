# 03 — Catalog Database & Storage Architecture

Companion DDL: [`schema/catalog-v1.sql`](schema/catalog-v1.sql) (validated with `sqlite3`).

## 1. Principle: one portable catalog, originals stay put

- One central **SQLite** database indexes photos on *many* external SSDs.
- Originals remain in their existing folders on those SSDs. The app never
  requires importing/moving a library (copy-ingest only on explicit request).
- The catalog is *expendable*: it can be rebuilt by rescanning volumes +
  reading sidecars. Files + sidecars are the truth; the catalog is an index.
- Thumbnails/previews are disposable cache, regenerated on demand.

## 2. Database placement & settings

```
~/Library/Application Support/PHOTO/Catalog/
  catalog.sqlite3            (+ catalog.sqlite3-wal / -shm)
  backups/                   catalog-2027-01-01T120000Z.sqlite3  (+ sha256 manifest)
  backups/sidecar-prewrite/  <asset-uuid>/<timestamp>.xmp  (pre-write copies, keep last 10/asset)
~/Library/Caches/PHOTO/
  thumbs/<first2>/<asset-uuid>.thumb256.jpg   (also 512, preview1600, preview2560 — see cache_files)
```
- Pragmas: `journal_mode=WAL`, `foreign_keys=ON`, `synchronous=FULL` for
  catalog-writing transactions (integrity first; WAL keeps readers fast while
  drives are offline). `PRAGMA user_version` carries the schema version;
  migrations run transactionally with a backup taken *before* each migration.
- Access layer: candidate **GRDB.swift (MIT)** for typed records/observation,
  or a thin direct-C-API wrapper. **SwiftData is rejected** for the catalog —
  we need explicit schema ownership, a plain `.sqlite3` file other tools can
  open, and WAL/multi-reader control. Decide with the M3 prototype (doc 08).

## 3. Schema overview

Full DDL in `catalog-v1.sql`. Key tables:

| Table | Purpose |
|---|---|
| `volumes` | SSD identity: filesystem UUID (unique where available), last-seen name, fs type, online hint |
| `folders` | Per-volume relative folder paths (folders are volume-relative, so renames on one volume don't poison another) |
| `assets` | One row per photo: volume+relative path (unique), size/mtime, kind, camera, rating/label/flag, tier-1 fast fingerprint, optional full SHA-256 |
| `camera_bodies` | Photographer's own configured bodies (make/model/nickname/role) — no giant built-in camera DB |
| `metadata_cache` | Display/search fields only (caption, headline, creator, copyright, GPS) + hash of source metadata for change detection |
| `asset_keywords` | Flat (`dc:subject`) + hierarchical (`lr:hierarchicalSubject`) keywords |
| `adjustments` | Non-destructive Refine settings JSON per asset, tagged with engine (`apple-ciraw`/`libraw`) + version |
| `sidecars` | XMP sidecar path, hash, last verified, backup reference |
| `cache_files` | Thumbnail/preview files: kind, path, dimensions, source fingerprint at generation |
| `ingest_jobs` | Audit trail for scans/copy-ingests (counts, errors) |
| `relink_candidates` | Scored relink proposals with breakdown JSON — nothing auto-links |
| `resource_packs` | Camera-support downloads/imports with licence + checksum provenance |
| `export_presets` | Delivery presets incl. max-bytes + quality floor (doc 07) |
| `assets_fts` | FTS5 over filename/caption/headline/creator |

Identifiers: app-generated UUIDs for assets/volumes (stable across relinks,
renames, and drive replacement). `assets UNIQUE(volume_id, relative_path)`
prevents double-indexing the same file on the same volume.

## 4. External-SSD storage strategy

1. **In place.** Scan = walk volume → stat → read headers/metadata only.
2. **Copy-ingest (explicit opt-in):** copy → SHA-256 verify source vs
   destination → only then index destination. Source is never deleted by the
   app. Partial copies are quarantined and resumable (`ingest_jobs`).
3. **IDs come from fingerprints + sidecars**, not filenames (doc 06).
4. **Offline is normal:** `assets` rows for disconnected volumes still browse
   via cached thumbnails/previews; UI badges them "Offline — volume not
   connected"; export of unavailable originals is blocked with a clear reason.
5. **Optional volume marker:** a small `.photo-volume.json` at a volume root
   (written only with explicit permission) storing app volume UUID + first-seen
   time — a helpful extra signal, never the sole identity (users may decline).

## 5. Integrity & recovery

- Nightly/in-launch periodic catalog backup (rotating, checksummed,
  `PRAGMA integrity_check` on write). Pre-migration backup always.
- On launch: `integrity_check` (quick) before writes; failure → offer
  restore-from-backup or rebuild-by-rescan. Originals are never at risk
  from catalog damage.
- Case-insensitive filesystems (default APFS): relative paths stored as seen;
  uniqueness comparisons use `COLLATE NOCASE` semantics at the app layer and
  are covered by tests with `DSC0001.RAF` vs `dsc0001.raf` fixtures.
