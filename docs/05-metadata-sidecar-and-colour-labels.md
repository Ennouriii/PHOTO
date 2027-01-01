# 05 — Metadata, Sidecars, Colour Labels & Round-Trip Fidelity

Metadata integrity is priority #2. The governing rule: **we may change only
the fields the user edited; everything else — known or unknown — survives.**

## 1. Where metadata lives

| File type | Authoritative store | Our write behaviour |
|---|---|---|
| RAW (RAF, NEF, CR2, ARW…) | XMP sidecar `NAME.xmp` next to original | Surgical XML writer (below); original bytes never touched |
| JPEG (camera original) | Embedded XMP/IPTC/EXIF | Explicit-edit only: backup copy → atomic replace → verify → rollback on mismatch (see §3) |
| Exported copies | Embedded (copied from source + our edits) | Written freely by Export; verified before delivery report |

Reading: fast path via ImageIO dictionaries for display; sidecar XMP parsed
for our fields. Unknown XMP namespaces/properties are *carried*, never parsed-away.

## 2. Surgical sidecar writer

- Parse sidecar as XML DOM → mutate only known nodes/attributes we own
  (`xmp:Rating`, `xmp:Label`, `dc:subject`, `lr:hierarchicalSubject`, caption
  family below) → serialize preserving other nodes/namespaces →
  write temp file in same folder → `fsync` → atomic rename → re-read & verify
  intended fields + hash of untouched subtrees.
- Pre-write backup of the previous sidecar version into the catalog backup
  area (`sidecars.backup_ref`, keep last 10). No `.bak` litter next to photos.
- If no sidecar exists, create a minimal valid XMP packet. If a sidecar is
  malformed, **stop and report** — never "repair" by dropping content.

## 3. Embedded writes (JPEG originals / exports)

Layered strategy, decided at the M4 gate with evidence:

1. **v1 shipped path:** sidecars for RAW; for JPEG originals, narrow embedded
   XMP-segment writer *only if* the round-trip corpus (§5) passes 100%;
   otherwise embedded JPEG editing is deferred and edits are mirrored to a
   sidecar + catalog until the gate passes.
2. **Oracle:** ExifTool in CI (brew) generates/compares tag dumps — its
   upstream licence statements are inconsistent (doc 08), so it is
   **not bundled** in v1. If M4 shows a bundled full writer is required,
   bundling proceeds only after licence clarification/sign-off. Exiv2 linking
   is rejected in v1 (GPL-2.0-or-later).
3. Any embedded write to an original: full-file backup first (catalog backup
   area, SHA-256 recorded), temp-file write, verify (re-read tags + image
   dimensions + decode check), atomic swap, else rollback + report.

## 4. Field mapping (MWG-aligned subset)

| UI field | XMP (authoritative) | IPTC-IIM mirror (JPEG) | Notes |
|---|---|---|---|
| Caption | `dc:description` (x-default) | Caption-Abstract | |
| Headline | `photoshop:Headline` | Headline | |
| Keywords (flat) | `dc:subject` | Keywords | ordered bag |
| Keywords (hierarchy) | `lr:hierarchicalSubject` | — | pipe-paths; flat bag contains every level (search-friendly, Lightroom-compatible) |
| Creator | `dc:creator` | By-line | |
| Copyright | `dc:rights` (x-default) | Copyright Notice | |
| Rating | `xmp:Rating` 0–5 | — | Lightroom reject = `-1`: written only when flag=reject ∧ rating=0, documented; read back as reject |
| Colour label | `xmp:Label` (see §6) | — | |
| GPS | EXIF GPS IFD | — | read/display; write only via gate in §3 |

## 5. Mandatory round-trip tests (M4 gate)

For each corpus file (synthetic + fixture JPEGs/RAFs with *extended* metadata
planted, incl. invented unknown namespaces like `acme:Custom@property`):

1. Dump all tags (ExifTool oracle in CI) → edit **caption only** → write →
   dump again → diff must contain *only* caption-family fields.
2. Repeat per field: keywords, copyright, creator, headline, GPS (where writable).
3. Unknown-property survival asserted by name; sidecar untouched-subtree hash
   asserted; JPEG case additionally asserts pixel data hash unchanged outside
   metadata segments and file still decodes everywhere ImageIO does.
4. Failure drill: corrupt the temp write mid-way → original/sidecar intact,
   backup offered, error reported (see R1).

## 6. Colour labels & ratings — interoperability convention

**Ratings:** `xmp:Rating` integer 0–5 (absent/0 = unrated), reject flag maps
to `-1` only under the rule in §4.

**Labels:** stable internal IDs independent of display names (renaming "Blue"
to "Selects" in Settings never changes stored data):

| Internal ID | Colour (default name) | `xmp:Label` written | `colour_label_id` |
|---|---|---:|---:|
| `label.blue` | Blue | `Blue` | 1 |
| `label.green` | Green | `Green` | 2 |
| `label.yellow` | Yellow | `Yellow` | 3 |
| `label.red` | Red | `Red` | 4 |
| `label.purple` | Purple | `Purple` | 5 |
| *(none)* | — | *(absent)* | NULL |

- **Unknown external labels** (e.g. `Lavender`, `Magenta` from another app):
  stored verbatim in `assets.external_label_raw`, shown as
  "External: Lavender", internal colour stays none. Assigning one of our six
  colours is an explicit act that warns it replaces the external value;
  clearing removes `xmp:Label` only after the same warning.
- Case: written values are capitalised exactly as above; reads compare
  case-insensitively but preserve the raw string when unknown.
- Round-trip fixtures cover: our six, unknown label, absent label, label+
  rating combinations, and reject-vs-rating interplay. Lightroom/Photo
  Mechanic manual checks are scripted where licences permit (no app
  redistribution in CI); behaviour is documented from their public XMP
  conventions (`xmp:Rating`, `xmp:Label`, `lr:hierarchicalSubject`).

## 7. Limitations (documented, accepted)

- IPTC-IIM-only legacy fields with no XMP equivalent are preserved on
  embedded writes but not newly authored.
- Hierarchical keywords lose structure in tools reading only `dc:subject` —
  accepted standard behaviour; flat bag still carries every level.
