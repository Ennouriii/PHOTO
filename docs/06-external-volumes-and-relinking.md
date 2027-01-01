# 06 — External Volume Identity & Relinking

## 1. Identity signals (in decreasing strength)

| Signal | Source | Strength | Caveats |
|---|---|---|---|
| Volume UUID | APFS/HFS+ volume UUID via DiskArbitration/`IOKit` | Strong | exFAT/FAT volumes may expose only a serial-style identifier or none — then strength drops and other signals carry the load |
| Optional marker file | `.photo-volume.json` at volume root (explicit permission only) | Strong *if present* | User may delete/decline; never required |
| Volume name | `volumes.volume_name` | Weak–medium | Renames happen; clones share names |
| Relative path | `assets.relative_path` | Strong *within* a known volume | Folder moves/renames break it — that's what relinking repairs |
| Size + mtime | stat at scan | Medium | Rewrites change mtime; copies preserve size usually |
| Tier-1 fingerprint | hash(size ‖ mtime ‖ head/tail blocks) | Medium–strong | Cheap; computed at ingest/scan |
| Full SHA-256 | whole file | Strongest | Expensive — computed on ingest (copy path), on demand for ambiguity, and lazily in background; **never** for every file on every scan |

Tiered verification on every launch/reconnect: ① volume identity →
② expected relative path exists? → ③ size (and mtime) match? →
④ fingerprint/SHA-256 **only when ambiguity remains**.

## 2. Relink scoring (per candidate asset)

| Evidence | Points |
|---|---:|
| Volume UUID exact match | +40 |
| Marker-file UUID match | +40 (capped with above at 40) |
| Volume name match | +10 |
| Relative path exact | +30 |
| Parent folder renamed but filename + size match | +15 |
| File size match | +15 |
| mtime match | +5 |
| Tier-1 fingerprint match | +20 |
| Full SHA-256 match | +50 (decisive) |
| Filename match alone | +5 (never sufficient) |

Thresholds: **≥90** auto-linkable (still summarised in one confirmation
report with undo) · **60–89** requires per-item user confirmation ·
**<60** or **multiple candidates within 10 points of each other** → presented
as an explicit choice list; ties are *never* broken silently. Every decision
persists a `relink_candidates` row (score + breakdown JSON) for audit/undo.

Manual paths mirror the same engine: **Relink Missing Volume** (whole-drive
replacement) and **Relink Folder** (moved/renamed subtree), each producing
the same scored candidate list before anything is written.

## 3. Scenario tests (M3 gate, all automated with temp volumes)

1. SSD disconnect/reconnect — availability flips; zero catalog edits.
2. Volume renamed — UUID tier keeps identity; name signal noted as changed.
3. Folder relocated/renamed — path-tier breaks, fingerprint tier relinks.
4. Drive replaced (new UUID, same content) — scored candidates, user confirms.
5. Duplicate filenames in different assignments — must *not* cross-link;
   ambiguity UI asserted.
6. Missing files — stay indexed, badged offline/missing, export blocked.
7. exFAT-style volume without UUID — name+path+fingerprint path exercised.

## 4. Offline behaviour

Catalog browsing, culling state, metadata *cache* edits, and adjustments all
work offline. Sidecar writes for offline originals are queued as pending
intent (visible in UI) and flushed on reconnect — or blocked with a clear
message; queued-because-offline is never silently dropped.
